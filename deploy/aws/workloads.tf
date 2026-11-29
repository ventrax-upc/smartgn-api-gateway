resource "aws_elasticache_subnet_group" "rate_limit" {
  name       = "${var.name}-rate-limit"
  subnet_ids = sort(tolist(var.private_subnet_ids))
}

resource "aws_elasticache_replication_group" "rate_limit" {
  replication_group_id       = "${var.name}-limiter"
  description                = "Dedicated shared SmartGN Gateway rate counters"
  engine                     = "redis"
  engine_version             = "7.1"
  node_type                  = "cache.t4g.small"
  num_cache_clusters         = 2
  automatic_failover_enabled = true
  multi_az_enabled           = true
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"
  subnet_group_name          = aws_elasticache_subnet_group.rate_limit.name
  security_group_ids         = [aws_security_group.rate_limit.id]
}

resource "aws_ecs_cluster" "edge" {
  name = "${var.name}-edge"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}

resource "aws_cloudwatch_log_group" "edge" {
  for_each          = local.edge
  name              = "/ecs/${var.name}/${each.key}"
  retention_in_days = 30
}

data "aws_region" "current" {}

resource "aws_iam_role" "execution" {
  for_each = local.edge
  name     = "${var.name}-${each.key}-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "execution" {
  for_each   = local.edge
  role       = aws_iam_role.execution[each.key].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "secrets" {
  name = "${var.name}-gateway-secret"
  role = aws_iam_role.execution["gateway"].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.gateway_secret_arn
      }], var.gateway_secret_kms_key_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = var.gateway_secret_kms_key_arn
    }])
  })
}

resource "aws_iam_role_policy" "edge_tls" {
  for_each = local.edge
  name     = "${var.name}-edge-tls-secret"
  role     = aws_iam_role.execution[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = var.edge_tls_secret_arn
      }], var.edge_tls_secret_kms_key_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = var.edge_tls_secret_kms_key_arn
    }])
  })
}

locals {
  images = { gateway = var.gateway_image, spa = var.spa_image }
  gateway_secret_keys = concat(
    ["JWT_SECRET", "INTERNAL_SERVICE_TOKEN", "SMARTGN_ADMIN_PASSWORD"],
    var.provider_receipts_enabled ? [
      "RESEND_WEBHOOK_SECRET", "TWILIO_RECEIPTS_AUTH_TOKEN",
      "INFOBIP_RECEIPTS_USER", "INFOBIP_RECEIPTS_PASSWORD"
    ] : []
  )
  gateway_environment = merge(
    { for key, dependency in var.gateway_dependencies : key => dependency.url },
    var.provider_receipts_enabled ? { PROVIDER_RECEIPTS_ORIGIN = "https://${var.api_hostname}" } : {},
    {
      API_PORT                = "8000"
      NODE_ENV                = "production"
      TRUST_PROXY_HOPS        = "1"
      RATE_LIMIT_REDIS_URL    = "rediss://${aws_elasticache_replication_group.rate_limit.primary_endpoint_address}:6379"
      CORS_ORIGINS            = "https://${var.spa_hostname},${var.landing_origin}"
      SMARTGN_CONFIG_PROFILE  = var.config_profile
      SMARTGN_CONFIG_REQUIRED = "true"
      SMARTGN_ADMIN_USERNAME  = var.gateway_admin_username
      ADMIN_SERVICE_URL       = "https://${var.api_hostname}"
    }
  )
  spa_environment = {
    SMARTGN_GATEWAY_SCHEME   = "https"
    SMARTGN_GATEWAY_UPSTREAM = var.api_hostname
    SMARTGN_DNS_RESOLVER     = "169.254.169.253"
  }
  container_environment = {
    gateway = local.gateway_environment
    spa     = local.spa_environment
  }
}

resource "aws_ecs_task_definition" "edge" {
  for_each                 = local.edge
  family                   = "${var.name}-${each.key}"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.execution[each.key].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name        = each.key
    image       = local.images[each.key]
    essential   = true
    environment = [for key, value in local.container_environment[each.key] : { name = key, value = value }]
    secrets = each.key == "gateway" ? [
      for key in local.gateway_secret_keys :
      { name = key, valueFrom = "${var.gateway_secret_arn}:${key}::" }
    ] : []
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.edge[each.key].name
        awslogs-region        = data.aws_region.current.region
        awslogs-stream-prefix = "task"
      }
    }
    }, {
    name       = "edge-tls"
    image      = var.edge_tls_image
    essential  = true
    dependsOn  = [{ containerName = each.key, condition = "START" }]
    entryPoint = ["/bin/sh", "-c"]
    command = [templatefile("${path.module}/edge-tls.sh.tftpl", {
      tls_port = local.edge_tls_port
      app_port = each.value.port
    })]
    portMappings = [{
      containerPort = local.edge_tls_port
      protocol      = "tcp"
    }]
    secrets = [
      for key in ["EDGE_TLS_CERT_PEM", "EDGE_TLS_KEY_PEM"] :
      { name = key, valueFrom = "${var.edge_tls_secret_arn}:${key}::" }
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.edge[each.key].name
        awslogs-region        = data.aws_region.current.region
        awslogs-stream-prefix = "task"
      }
    }
  }])

  lifecycle {
    precondition {
      condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9/_-]+@sha256:[a-f0-9]{64}$", local.images[each.key]))
      error_message = "Provide a private ECR image pinned by digest."
    }
  }
}

resource "aws_ecs_service" "edge" {
  for_each                           = local.edge
  name                               = each.key
  cluster                            = aws_ecs_cluster.edge.id
  task_definition                    = aws_ecs_task_definition.edge[each.key].arn
  desired_count                      = each.value.replicas
  launch_type                        = "FARGATE"
  platform_version                   = "1.4.0"
  availability_zone_rebalancing      = "ENABLED"
  health_check_grace_period_seconds  = 120
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  wait_for_steady_state              = true

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    assign_public_ip = false
    subnets          = sort(tolist(var.private_subnet_ids))
    security_groups  = [aws_security_group.tasks[each.key].id]
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.edge[each.key].arn
    container_name   = "edge-tls"
    container_port   = local.edge_tls_port
  }

  depends_on = [
    aws_lb_listener_rule.api,
    aws_lb_listener_rule.spa_api,
    aws_lb_listener_rule.spa,
    aws_iam_role_policy_attachment.execution,
    aws_iam_role_policy.secrets,
    aws_iam_role_policy.edge_tls,
    aws_vpc_security_group_ingress_rule.backend_from_gateway,
    aws_vpc_security_group_egress_rule.gateway_to_backend,
    aws_vpc_security_group_ingress_rule.redis_from_gateway,
    aws_vpc_security_group_egress_rule.gateway_to_redis,
    aws_vpc_security_group_ingress_rule.task_from_alb,
    aws_vpc_security_group_egress_rule.alb_to_task,
    aws_vpc_security_group_egress_rule.task_https
  ]
}
