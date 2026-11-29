mock_provider "aws" {
  mock_data "aws_subnet" {
    defaults = {
      vpc_id               = "vpc-0123456789abcdef0"
      availability_zone_id = "use1-az1"
    }
  }
}
override_data {
  target = data.aws_subnet.public["subnet-00000000000000002"]
  values = { availability_zone_id = "use1-az2", vpc_id = "vpc-0123456789abcdef0" }
}
override_data {
  target = data.aws_subnet.private["subnet-00000000000000004"]
  values = { availability_zone_id = "use1-az2", vpc_id = "vpc-0123456789abcdef0" }
}
run "edge_ingress" {
  command = plan
  assert {
    condition     = aws_ecs_service.edge["gateway"].desired_count == 2 && aws_ecs_service.edge["spa"].desired_count == 2
    error_message = "Both edge services must run redundant private tasks."
  }
  assert {
    condition     = aws_lb_listener_rule.spa_api.priority < aws_lb_listener_rule.spa.priority && aws_lb.web.xff_header_processing_mode == "append" && !aws_lb.web.enable_xff_client_port
    error_message = "SPA API requests must bypass Nginx with stable ALB client-IP forwarding."
  }
  assert {
    condition = alltrue([
      for key, group in aws_lb_target_group.edge :
      group.protocol == "HTTPS" && alltrue([for check in group.health_check : check.protocol == "HTTPS"]) &&
      one(aws_ecs_service.edge[key].load_balancer).container_name == "edge-tls" &&
      one(aws_ecs_service.edge[key].load_balancer).container_port == group.port &&
      aws_vpc_security_group_ingress_rule.task_from_alb[key].from_port == group.port &&
      aws_vpc_security_group_egress_rule.alb_to_task[key].to_port == group.port
    ])
    error_message = "Use HTTPS for edge traffic and health checks, registering only the TLS sidecars."
  }
  assert {
    condition     = aws_elasticache_replication_group.rate_limit.transit_encryption_enabled && aws_elasticache_replication_group.rate_limit.at_rest_encryption_enabled && aws_elasticache_replication_group.rate_limit.multi_az_enabled
    error_message = "Require an encrypted Multi-AZ shared rate limiter."
  }
  assert {
    condition     = aws_lb_listener.mqtt.protocol == "TCP" && aws_lb_listener.mqtt.port == 8883
    error_message = "The MQTT listener must pass TLS through to EMQX."
  }
  assert {
    condition = (
      try(local.gateway_environment.PROVIDER_RECEIPTS_ORIGIN, null) ==
      (var.provider_receipts_enabled ? "https://${var.api_hostname}" : null)
      && length(setintersection(toset(local.gateway_secret_keys), toset([
        "RESEND_WEBHOOK_SECRET", "TWILIO_RECEIPTS_AUTH_TOKEN",
        "INFOBIP_RECEIPTS_USER", "INFOBIP_RECEIPTS_PASSWORD"
      ]))) == (var.provider_receipts_enabled ? 4 : 0)
    )
    error_message = "Receipt callbacks require the public HTTPS origin and all four provider credential keys only when enabled."
  }
}
