# enable_rds = false이면 모두 null입니다.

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
