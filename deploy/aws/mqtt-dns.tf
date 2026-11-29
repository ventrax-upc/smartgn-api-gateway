resource "aws_vpc_security_group_egress_rule" "nlb_to_broker" {
  security_group_id            = aws_security_group.ingress["mqtt"].id
  referenced_security_group_id = var.broker_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 8883
  to_port                      = 8883
}

resource "aws_vpc_security_group_ingress_rule" "broker_from_nlb" {
  security_group_id            = var.broker_security_group_id
  referenced_security_group_id = aws_security_group.ingress["mqtt"].id
  ip_protocol                  = "tcp"
  from_port                    = 8883
  to_port                      = 8883
}

resource "aws_lb" "mqtt" {
  name                             = "${var.name}-mqtt"
  load_balancer_type               = "network"
  security_groups                  = [aws_security_group.ingress["mqtt"].id]
  subnets                          = sort(tolist(var.public_subnet_ids))
  enable_cross_zone_load_balancing = true
}

resource "aws_lb_target_group" "broker" {
  name        = "${var.name}-mqtt"
  vpc_id      = var.vpc_id
  target_type = "ip"
  protocol    = "TCP"
  port        = 8883

  health_check {
    protocol = "TCP"
    interval = 10
  }
}

resource "aws_lb_target_group_attachment" "broker" {
  target_group_arn = aws_lb_target_group.broker.arn
  target_id        = var.broker_target_ip
}

resource "aws_lb_listener" "mqtt" {
  load_balancer_arn = aws_lb.mqtt.arn
  port              = 8883
  protocol          = "TCP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.broker.arn
  }
}

resource "aws_route53_record" "edge" {
  for_each = {
    api  = { hostname = var.api_hostname, lb = aws_lb.web }
    spa  = { hostname = var.spa_hostname, lb = aws_lb.web }
    mqtt = { hostname = var.mqtt_hostname, lb = aws_lb.mqtt }
  }

  zone_id = var.hosted_zone_id
  name    = each.value.hostname
  type    = "A"

  alias {
    name                   = each.value.lb.dns_name
    zone_id                = each.value.lb.zone_id
    evaluate_target_health = true
  }
}
