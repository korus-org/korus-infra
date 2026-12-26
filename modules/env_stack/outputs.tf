# db_*는 enable_rds = false이면 모두 null입니다.

output "db_address" {
  description = "RDS 접속 주소"
  value       = one(aws_db_instance.main[*].address)
}

output "db_name" {
  description = "기본 데이터베이스 이름"
  value       = one(aws_db_instance.main[*].db_name)
}

output "db_master_secret_arn" {
  description = "마스터 암호가 든 Secrets Manager ARN. 초기 설정에만 쓰고 앱 역할에는 읽기 권한을 주지 않습니다."
  value       = one(aws_db_instance.main[*].master_user_secret[0].secret_arn)
}

output "api_url" {
  description = "백엔드 API 주소 (프론트의 VITE_API_BASE_URL)"
  value       = "https://${local.api_host}"
}

output "monitor_url" {
  description = "Grafana 주소. enable_monitor_ingress = false이면 null입니다."
  value       = var.enable_monitor_ingress ? "https://${local.monitor_host}" : null
}

output "nat_public_ip" {
  description = "앱 서버가 외부 API를 호출할 때 쓰는 공인 IP. 환경을 다시 만들면 바뀝니다."
  value       = aws_eip.nat.public_ip
}
