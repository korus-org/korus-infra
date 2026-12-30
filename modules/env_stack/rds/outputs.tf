output "address" {
  description = "RDS 접속 주소"
  value       = aws_db_instance.main.address
}

output "db_name" {
  description = "기본 데이터베이스 이름"
  value       = aws_db_instance.main.db_name
}

output "master_secret_arn" {
  description = "마스터 암호가 든 Secrets Manager ARN"
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "alarm_names" {
  description = "RDS 경보 이름 목록"
  value = [
    aws_cloudwatch_metric_alarm.rds_free_storage_low.alarm_name,
    aws_cloudwatch_metric_alarm.rds_cpu_credit_low.alarm_name,
  ]
}
