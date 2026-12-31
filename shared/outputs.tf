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
  description = "배포 번들 버킷 이름"
  value       = aws_s3_bucket.main["deploy"].bucket
}

output "docs_bucket_name" {
  description = "문서 버킷 이름"
  value       = aws_s3_bucket.main["docs"].bucket
}

output "domain_name" {
  description = "프론트(루트 · www) · api · monitor에 쓸 도메인"
  value       = var.domain_name
}

output "route53_zone_id" {
  description = "api · monitor Alias를 추가할 호스팅 영역 ID"
  value       = aws_route53_zone.main.zone_id
}

output "route53_name_servers" {
  description = "도메인을 구입한 곳에 등록할 네임서버 4개"
  value       = aws_route53_zone.main.name_servers
}

output "acm_certificate_arn" {
  description = "ALB HTTPS 리스너에 붙일 인증서 ARN (발급이 끝난 뒤에만 출력)"
  value       = aws_acm_certificate_validation.main.certificate_arn
}

output "backend_repository_url" {
  description = "백엔드 이미지를 올릴 ECR 주소"
  value       = aws_ecr_repository.backend.repository_url
}

output "image_digest_parameter_names" {
  description = "실행할 이미지 다이제스트를 적는 파라미터 이름 (dev, demo)"
  value       = { for env, parameter in aws_ssm_parameter.backend_image_digest : env => parameter.name }
}

output "log_group_names" {
  description = "CloudWatch 로그 그룹 이름 (\"dev/app\", \"dev/monitoring\" 등)"
  value       = { for key, group in aws_cloudwatch_log_group.main : key => group.name }
}

output "alerts_topic_arn" {
  description = "CloudWatch 경보를 보낼 SNS 토픽 ARN"
  value       = aws_sns_topic.alerts.arn
}

output "ci_role_arns" {
  description = "GitHub Actions OIDC 역할 ARN (infra-plan, infra-shared-apply, infra-dev-lifecycle, infra-demo-apply, backend-deploy)"
  value       = { for name, role in aws_iam_role.ci : name => role.arn }
}
