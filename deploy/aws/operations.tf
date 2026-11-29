resource "aws_cloudwatch_metric_alarm" "unhealthy_edge" {
  for_each            = local.edge
  alarm_name          = "${var.name}-${each.key}-insufficient-healthy-targets"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = each.value.replicas
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [var.alarm_topic_arn]

  dimensions = {
    LoadBalancer = aws_lb.web.arn_suffix
    TargetGroup  = aws_lb_target_group.edge[each.key].arn_suffix
  }
}

resource "aws_cloudwatch_metric_alarm" "unhealthy_broker" {
  alarm_name          = "${var.name}-mqtt-no-healthy-target"
  namespace           = "AWS/NetworkELB"
  metric_name         = "HealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [var.alarm_topic_arn]

  dimensions = {
    LoadBalancer = aws_lb.mqtt.arn_suffix
    TargetGroup  = aws_lb_target_group.broker.arn_suffix
  }
}

output "web_endpoints" {
  value = {
    api = "https://${var.api_hostname}"
    spa = "https://${var.spa_hostname}"
  }
}

output "mqtt_endpoint" {
  value = "mqtts://${var.mqtt_hostname}:8883"
}

output "target_group_arns" {
  value = merge({ for key, group in aws_lb_target_group.edge : key => group.arn }, { mqtt = aws_lb_target_group.broker.arn })
}
