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
  description = "NAT Gateway와 RDS를 둘 가용 영역. 예: ap-southeast-2a"
  type        = string
}

# ------------------------------------------------------------------------------
# NAT Gateway와 ALB (INFRA-006)
# ------------------------------------------------------------------------------
variable "vpc_id" {
  description = "VPC ID (shared의 vpc_id 출력값)"
  type        = string
}

variable "public_subnet_ids" {
  description = "퍼블릭 서브넷 ID (shared의 public_subnet_ids 출력값). ALB는 모든 서브넷에, NAT Gateway는 primary_availability_zone의 서브넷에 둡니다."
  type        = map(string)

  validation {
    condition     = length(var.public_subnet_ids) >= 2
    error_message = "ALB에는 서로 다른 가용 영역의 퍼블릭 서브넷이 2개 이상 필요합니다."
  }

  validation {
    condition     = contains(keys(var.public_subnet_ids), substr(var.primary_availability_zone, -1, 1))
    error_message = "primary_availability_zone에 해당하는 퍼블릭 서브넷이 없습니다."
  }
}

variable "app_route_table_ids" {
  description = "NAT 기본 경로를 추가할 앱 라우팅 테이블 ID (shared의 app_route_table_ids 출력값)"
  type        = map(string)
}

variable "alb_security_group_id" {
  description = "ALB에 붙일 보안 그룹 ID (shared의 security_group_ids[\"alb\"])"
  type        = string
}

variable "domain_name" {
  description = "api, monitor, worker를 붙일 도메인. 예: example.com"
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name))
    error_message = "domain_name은 https://나 끝의 / 없이 example.com 형식으로 적어야 합니다."
  }
}

variable "route53_zone_id" {
  description = "domain_name의 Route 53 호스팅 영역 ID (shared의 route53_zone_id 출력값)"
  type        = string
}

variable "acm_certificate_arn" {
  description = "*.<도메인>을 포함한 ACM 인증서 ARN (shared의 acm_certificate_arn 출력값). ALB와 같은 리전이어야 합니다."
  type        = string
}

variable "enable_monitor_ingress" {
  description = "monitor.<도메인>으로 Grafana를 외부에 공개할지 여부. false로 바꾸면 404를 돌려줍니다."
  type        = bool
  default     = true
}

variable "enable_worker_mtls" {
  description = "집 노트북 워커용 worker.<도메인>:8443 생성 여부. 켜면 신뢰 저장소 요금이 시간당 나갑니다."
  type        = bool
  default     = false

  validation {
    condition = !var.enable_worker_mtls || (
      var.worker_ca_bundle_bucket != null && var.worker_ca_bundle_key != null && length(var.worker_ingress_cidrs) > 0
    )
    error_message = "enable_worker_mtls를 켜려면 worker_ca_bundle_bucket, worker_ca_bundle_key, worker_ingress_cidrs가 필요합니다."
  }
}

variable "worker_ca_bundle_bucket" {
  description = "워커 인증서를 발급한 CA 인증서(PEM)가 있는 S3 버킷 이름"
  type        = string
  default     = null
}

variable "worker_ca_bundle_key" {
  description = "CA 인증서 파일의 S3 키. 개인키는 올리지 않습니다."
  type        = string
  default     = null
}

variable "worker_ingress_cidrs" {
  description = "8443에 접속할 수 있는 주소 대역. 가능하면 워커의 공인 IP만 적습니다. 예: [\"203.0.113.10/32\"]"
  type        = list(string)
  default     = []
}
