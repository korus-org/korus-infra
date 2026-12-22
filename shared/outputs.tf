output "aws_region" {
  description = "shared가 적용된 AWS 리전"
  value       = var.aws_region
}

output "primary_az_suffix" {
  description = "NAT Gateway, 모니터링 서버, RDS를 둘 가용 영역 접미사"
  value       = var.az_suffixes[0]
}

output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.main.id
}

output "public_subnet_ids" {
  description = "퍼블릭 서브넷 ID (가용 영역 접미사별)"
  value       = { for suffix, subnet in aws_subnet.public : suffix => subnet.id }
}

output "app_subnet_ids" {
  description = "앱 서브넷 ID (가용 영역 접미사별)"
  value       = { for suffix, subnet in aws_subnet.app : suffix => subnet.id }
}

output "db_subnet_ids" {
  description = "DB 서브넷 ID (가용 영역 접미사별)"
  value       = { for suffix, subnet in aws_subnet.db : suffix => subnet.id }
}

output "app_route_table_ids" {
  description = "앱 라우팅 테이블 ID (dev/·demo/에서 NAT 기본 경로를 추가할 대상)"
  value       = { for suffix, route_table in aws_route_table.app : suffix => route_table.id }
}

output "security_group_ids" {
  description = "보안 그룹 ID (alb, app, monitor, db)"
  value       = { for name, group in aws_security_group.main : name => group.id }
}

output "s3_endpoint_id" {
  description = "S3 Gateway Endpoint ID"
  value       = aws_vpc_endpoint.s3.id
}

output "deploy_bucket_name" {
  description = "INFRA-004에서 만들 배포 번들 버킷 이름"
  value       = local.deploy_bucket_name
}

output "docs_bucket_name" {
  description = "INFRA-004에서 만들 문서 버킷 이름"
  value       = local.docs_bucket_name
}
