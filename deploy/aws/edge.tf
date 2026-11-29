terraform {
  required_version = ">= 1.8, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

data "aws_subnet" "public" {
  for_each = var.public_subnet_ids
  id       = each.key
}

data "aws_subnet" "private" {
  for_each = var.private_subnet_ids
  id       = each.key
}

locals {
  edge = {
    gateway = { port = 8000, path = "/ready", replicas = 2 }
    spa     = { port = 80, path = "/healthz", replicas = 2 }
  }
  edge_tls_port = 8443
}

resource "aws_security_group" "ingress" {
  for_each    = toset(["https", "mqtt"])
  name_prefix = "${var.name}-${each.key}-"
  description = "SmartGN ${each.key} load balancer"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "tasks" {
  for_each    = local.edge
  name_prefix = "${var.name}-${each.key}-"
  description = "SmartGN ${each.key} private ECS tasks"
  vpc_id      = var.vpc_id
}

resource "aws_security_group" "rate_limit" {
  name_prefix = "${var.name}-rate-limit-"
  description = "SmartGN gateway rate-limit Redis"
  vpc_id      = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.ingress["https"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_ingress_rule" "mqtt" {
  for_each          = var.mqtt_client_cidrs
  security_group_id = aws_security_group.ingress["mqtt"].id
  cidr_ipv4         = each.key
  ip_protocol       = "tcp"
  from_port         = 8883
  to_port           = 8883
}

resource "aws_vpc_security_group_egress_rule" "alb_to_task" {
  for_each                     = local.edge
  security_group_id            = aws_security_group.ingress["https"].id
  referenced_security_group_id = aws_security_group.tasks[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = local.edge_tls_port
  to_port                      = local.edge_tls_port
}

resource "aws_vpc_security_group_ingress_rule" "task_from_alb" {
  for_each                     = local.edge
  security_group_id            = aws_security_group.tasks[each.key].id
  referenced_security_group_id = aws_security_group.ingress["https"].id
  ip_protocol                  = "tcp"
  from_port                    = local.edge_tls_port
  to_port                      = local.edge_tls_port
}

resource "aws_vpc_security_group_egress_rule" "task_https" {
  for_each          = local.edge
  security_group_id = aws_security_group.tasks[each.key].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "gateway_to_backend" {
  for_each                     = var.gateway_dependencies
  security_group_id            = aws_security_group.tasks["gateway"].id
  referenced_security_group_id = each.value.security_group_id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_ingress_rule" "backend_from_gateway" {
  for_each                     = var.gateway_dependencies
  security_group_id            = each.value.security_group_id
  referenced_security_group_id = aws_security_group.tasks["gateway"].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
}

resource "aws_vpc_security_group_egress_rule" "gateway_to_redis" {
  security_group_id            = aws_security_group.tasks["gateway"].id
  referenced_security_group_id = aws_security_group.rate_limit.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

resource "aws_vpc_security_group_ingress_rule" "redis_from_gateway" {
  security_group_id            = aws_security_group.rate_limit.id
  referenced_security_group_id = aws_security_group.tasks["gateway"].id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

resource "aws_lb" "web" {
  name                       = "${var.name}-web"
  load_balancer_type         = "application"
  security_groups            = [aws_security_group.ingress["https"].id]
  subnets                    = sort(tolist(var.public_subnet_ids))
  drop_invalid_header_fields = true
  xff_header_processing_mode = "append"
  enable_xff_client_port     = false

  lifecycle {
    precondition {
      condition = (
        length(toset([for subnet in data.aws_subnet.public : subnet.availability_zone_id])) >= 2 &&
        length(toset([for subnet in data.aws_subnet.private : subnet.availability_zone_id])) >= 2 &&
        alltrue([for subnet in concat(values(data.aws_subnet.public), values(data.aws_subnet.private)) : subnet.vpc_id == var.vpc_id])
      )
      error_message = "Use public and private subnets in at least two availability zones in the specified VPC."
    }
  }
}

resource "aws_lb_target_group" "edge" {
  for_each    = local.edge
  name        = "${var.name}-${each.key}-tls"
  vpc_id      = var.vpc_id
  target_type = "ip"
  protocol    = "HTTPS"
  port        = local.edge_tls_port

  lifecycle {
    create_before_destroy = true
  }

  health_check {
    protocol            = "HTTPS"
    path                = each.value.path
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.web.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.web_certificate_arn

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "api" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    host_header {
      values = [var.api_hostname]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.edge["gateway"].arn
  }
}

resource "aws_lb_listener_rule" "spa_api" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 20

  condition {
    host_header {
      values = [var.spa_hostname]
    }
  }

  condition {
    path_pattern {
      values = ["/api/*"]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.edge["gateway"].arn
  }
}

resource "aws_lb_listener_rule" "spa" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 30

  condition {
    host_header {
      values = [var.spa_hostname]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.edge["spa"].arn
  }
}
