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
  description = "배포 대상 AWS 리전 (시드니로 시작하고 나중에 서울 ap-northeast-2로 전환)"
  type        = string
  default     = "ap-southeast-2"

  validation {
    condition     = contains(["ap-northeast-2", "ap-southeast-2"], var.aws_region)
    error_message = "aws_region은 ap-northeast-2 또는 ap-southeast-2만 허용합니다."
  }
}

variable "az_suffixes" {
  description = "사용할 가용 영역 2개의 접미사. 첫 번째 영역에 NAT Gateway, 모니터링 서버, RDS를 둡니다."
  type        = list(string)
  default     = ["a", "c"]

  validation {
    condition     = length(var.az_suffixes) == 2 && length(distinct(var.az_suffixes)) == 2
    error_message = "az_suffixes에는 서로 다른 가용 영역 접미사 2개를 지정해야 합니다."
  }
}

variable "vpc_cidr" {
  description = "VPC 주소 대역. 서브넷 6개를 /24로 나누므로 /16이어야 합니다."
  type        = string
  default     = "10.42.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && endswith(var.vpc_cidr, "/16")
    error_message = "vpc_cidr은 10.42.0.0/16처럼 /16 대역이어야 합니다."
  }
}

variable "domain_name" {
  description = "app · api · monitor를 붙일 도메인. 예: example.com (TF_VAR_domain_name으로 전달)"
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name))
    error_message = "domain_name은 https://나 *. 없이 example.com처럼 소문자로 적어야 합니다."
  }
}

variable "alert_email" {
  description = "CloudWatch 경보를 받을 이메일. 공개 저장소에 남지 않도록 TF_VAR_alert_email로 전달합니다."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "유효한 이메일 주소를 TF_VAR_alert_email 환경변수로 전달해 주세요."
  }
}
