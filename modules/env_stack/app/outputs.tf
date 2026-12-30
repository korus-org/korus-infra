output "asg_name" {
  description = "앱 Auto Scaling Group 이름"
  value       = aws_autoscaling_group.app.name
}

output "role_arn" {
  description = "앱 EC2 IAM 역할 ARN"
  value       = aws_iam_role.app.arn
}

output "alarm_names" {
  description = "앱 경보 이름 목록"
  value = [
    aws_cloudwatch_metric_alarm.app_no_healthy_targets.alarm_name,
    aws_cloudwatch_metric_alarm.app_unhealthy_targets.alarm_name,
    aws_cloudwatch_metric_alarm.app_target_5xx.alarm_name,
  ]
}
