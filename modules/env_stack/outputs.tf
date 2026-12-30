# db_*는 enable_rds = false이면 모두 null입니다.

output "db_address" {
  description = "RDS 접속 주소"
  value       = one(module.rds[*].address)
}

output "db_name" {
  description = "기본 데이터베이스 이름"
  value       = one(module.rds[*].db_name)
}

output "db_master_secret_arn" {
  description = "마스터 암호가 든 Secrets Manager ARN. 초기 설정에만 쓰고 앱 역할에는 읽기 권한을 주지 않습니다."
  value       = one(module.rds[*].master_secret_arn)
}

output "api_url" {
  description = "백엔드 API 주소 (프론트의 VITE_API_BASE_URL)"
  value       = module.alb.api_url
}

output "monitor_url" {
  description = "Grafana 주소. enable_monitor_ingress = false이면 null입니다."
  value       = module.alb.monitor_url
}

output "nat_public_ip" {
  description = "앱 서버가 외부 API를 호출할 때 쓰는 공인 IP. 환경을 다시 만들면 바뀝니다."
  value       = module.nat.public_ip
}

output "app_asg_name" {
  description = "앱 Auto Scaling Group 이름"
  value       = module.app.asg_name
}

output "app_role_arn" {
  description = "앱 EC2 IAM 역할 ARN"
  value       = module.app.role_arn
}

output "monitoring_instance_id" {
  description = "모니터링 EC2 인스턴스 ID"
  value       = module.monitoring.instance_id
}

output "monitoring_private_ip" {
  description = "모니터링 EC2 사설 IP (앱 Alloy의 Loki 전송 대상)"
  value       = module.monitoring.private_ip
}

output "monitoring_role_arn" {
  description = "모니터링 EC2 IAM 역할 ARN"
  value       = module.monitoring.role_arn
}

output "alarm_names" {
  description = "생성된 CloudWatch 경보 이름 목록"
  value       = concat(module.app.alarm_names, module.monitoring.alarm_names, flatten(module.rds[*].alarm_names))
}
