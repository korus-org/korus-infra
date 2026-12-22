variable "project" {
  description = "리소스 이름에 사용할 프로젝트 식별자"
  type        = string
  default     = "korus"
}

variable "environment" {
  description = "환경 이름. demo는 삭제 보호와 백업을 켜고, dev는 매일 지울 수 있게 끕니다."
  type        = string

  validation {
    condition     = contains(["dev", "demo"], var.environment)
    error_message = "environment는 dev 또는 demo만 허용합니다."
  }
}

# ------------------------------------------------------------------------------
# RDS (INFRA-007)
# ------------------------------------------------------------------------------
variable "enable_rds" {
  description = "RDS 생성 여부. 켜 둔 시간만큼 요금이 나가므로 DB가 필요할 때만 true로 바꿉니다."
  type        = bool
  default     = false
}

variable "db_subnet_ids" {
  description = "DB 서브넷 ID (shared의 db_subnet_ids 출력값)"
  type        = map(string)

  validation {
    condition     = length(var.db_subnet_ids) >= 2
    error_message = "RDS 서브넷 그룹에는 서로 다른 가용 영역의 서브넷이 2개 이상 필요합니다."
  }
}

variable "db_security_group_id" {
  description = "RDS에 붙일 보안 그룹 ID (shared의 security_group_ids[\"db\"])"
  type        = string
}

variable "primary_availability_zone" {
  description = "RDS를 둘 가용 영역. 예: ap-southeast-2a"
  type        = string
}
