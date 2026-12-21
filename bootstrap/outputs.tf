output "aws_account_id" {
  description = "부트스트랩이 적용된 AWS 계정 ID"
  value       = local.account_id
}

output "aws_region" {
  description = "부트스트랩이 적용된 AWS 리전"
  value       = var.aws_region
}

output "tfstate_bucket_name" {
  description = "원격 Terraform State 저장용 S3 버킷 이름 (shared/ · dev/ · demo/ backend 설정에 사용)"
  value       = aws_s3_bucket.tfstate.bucket
}

output "tfstate_bucket_arn" {
  description = "원격 Terraform State 저장용 S3 버킷 ARN"
  value       = aws_s3_bucket.tfstate.arn
}

output "github_oidc_provider_arn" {
  description = "GitHub Actions OIDC Provider ARN (shared/iam_ci.tf 신뢰 정책에 사용)"
  value       = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

output "monthly_budget_name" {
  description = "생성된 AWS Budgets 월별 예산 이름"
  value       = aws_budgets_budget.monthly.name
}
