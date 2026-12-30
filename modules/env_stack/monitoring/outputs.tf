output "instance_id" {
  description = "모니터링 EC2 인스턴스 ID"
  value       = aws_instance.monitoring.id
}

output "private_ip" {
  description = "모니터링 EC2 사설 IP"
  value       = aws_instance.monitoring.private_ip
}

output "role_arn" {
  description = "모니터링 EC2 IAM 역할 ARN"
  value       = aws_iam_role.monitoring.arn
}

output "alarm_names" {
  description = "모니터링 경보 이름 목록"
  value = concat(
    [
      aws_cloudwatch_metric_alarm.monitoring_status_check.alarm_name,
      aws_cloudwatch_metric_alarm.monitoring_cpu_credit_low.alarm_name,
    ],
    aws_cloudwatch_metric_alarm.grafana_unhealthy[*].alarm_name,
  )
}
