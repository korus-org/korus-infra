variable "project" {
  description = "리소스 이름과 공통 태그에 사용할 프로젝트 식별자"
  type        = string
  default     = "korus"

  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.project))
    error_message = "project는 소문자 영문, 숫자, 하이픈(-)만 사용할 수 있습니다."
  }
}

variable "aws_region" {
  description = "배포 대상 AWS 리전 (서울 ap-northeast-2 기본, 조직 SCP 제한 계정에서는 시드니 ap-southeast-2 사용)"
  type        = string
  default     = "ap-northeast-2"

  validation {
    condition     = contains(["ap-northeast-2", "ap-southeast-2"], var.aws_region)
    error_message = "aws_region은 ap-northeast-2 또는 ap-southeast-2만 허용합니다."
  }
}

variable "state_bucket_name" {
  description = "Terraform 원격 State S3 버킷 이름 (비워 두면 <project>-tfstate-<account_id>-<region> 자동 생성)"
  type        = string
  default     = ""
}

variable "state_bucket_force_destroy" {
  description = "버킷 비우기 없이 삭제를 허용할지 여부 (평소 false 유지, 프로젝트 최종 철수 시에만 true)"
  type        = bool
  default     = false
}

variable "create_github_oidc_provider" {
  description = "계정에 GitHub Actions OIDC Provider를 새로 만들지 여부 (이미 존재하면 false로 두어 기존 Provider 참조)"
  type        = bool
  default     = true
}

variable "monthly_budget_limit_usd" {
  description = "AWS Budgets 월별 비용 알림 기준 금액 (USD)"
  type        = string
  default     = "45"

  validation {
    condition     = can(tonumber(var.monthly_budget_limit_usd)) && tonumber(var.monthly_budget_limit_usd) > 0
    error_message = "monthly_budget_limit_usd는 0보다 큰 숫자 문자열이어야 합니다."
  }
}

variable "budget_alert_email" {
  description = "예산 알림(실사용 50%·80%, 예측 100%) 수신 이메일 — 공개 저장소 보호를 위해 TF_VAR_budget_alert_email 환경변수로 주입"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.budget_alert_email))
    error_message = "유효한 이메일 주소를 TF_VAR_budget_alert_email 환경변수로 전달해 주세요."
  }
}
