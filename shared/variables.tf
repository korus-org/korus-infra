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
  description = "프론트(루트 · www) · api · monitor에 쓸 도메인. 예: example.com (TF_VAR_domain_name으로 전달)"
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

variable "github_org" {
  description = "GitHub OIDC 신뢰 정책에 허용할 조직(또는 사용자) 이름. 저장소를 옮길 때 이 변수와 ID 변수를 함께 바꿉니다."
  type        = string
  default     = "korus-org"

  validation {
    condition     = can(regex("^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$", var.github_org)) && !strcontains(var.github_org, "--")
    error_message = "github_org는 유효한 GitHub 조직 또는 사용자 이름이어야 합니다."
  }
}

variable "github_org_id" {
  description = "GitHub OIDC 불변 주체(use_immutable_subject)용 조직 숫자 ID. 비워 두면 이름만 사용합니다."
  type        = string
  default     = "371805748"

  validation {
    condition     = var.github_org_id == "" || can(regex("^[0-9]+$", var.github_org_id))
    error_message = "github_org_id는 비워 두거나 숫자 ID여야 합니다."
  }

  validation {
    condition     = var.github_org == "korus-org" || var.github_org_id != "371805748"
    error_message = "github_org를 바꿀 때는 새 조직의 github_org_id(또는 빈 문자열)도 함께 지정해야 합니다."
  }
}

variable "github_infra_repo" {
  description = "인프라 Terraform 워크플로가 실행되는 GitHub 저장소 이름"
  type        = string
  default     = "korus-infra"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.github_infra_repo)) && !contains([".", ".."], var.github_infra_repo)
    error_message = "github_infra_repo는 유효한 GitHub 저장소 이름이어야 합니다."
  }
}

variable "github_infra_repo_id" {
  description = "korus-infra 저장소의 숫자 ID (use_immutable_subject용, 비워 두면 이름만 사용)"
  type        = string
  default     = "1505512580"

  validation {
    condition     = var.github_infra_repo_id == "" || can(regex("^[0-9]+$", var.github_infra_repo_id))
    error_message = "github_infra_repo_id는 비워 두거나 숫자 ID여야 합니다."
  }

  validation {
    condition     = var.github_infra_repo == "korus-infra" || var.github_infra_repo_id != "1505512580"
    error_message = "github_infra_repo를 바꿀 때는 새 저장소의 github_infra_repo_id(또는 빈 문자열)도 함께 지정해야 합니다."
  }
}

variable "github_backend_repo" {
  description = "백엔드 이미지 빌드·배포 워크플로가 실행되는 GitHub 저장소 이름"
  type        = string
  default     = "korus-backend"

  validation {
    condition     = can(regex("^[A-Za-z0-9._-]+$", var.github_backend_repo)) && !contains([".", ".."], var.github_backend_repo)
    error_message = "github_backend_repo는 유효한 GitHub 저장소 이름이어야 합니다."
  }
}

variable "github_backend_repo_id" {
  description = "korus-backend 저장소의 숫자 ID (use_immutable_subject용, 비워 두면 이름만 사용)"
  type        = string
  default     = "1505523827"

  validation {
    condition     = var.github_backend_repo_id == "" || can(regex("^[0-9]+$", var.github_backend_repo_id))
    error_message = "github_backend_repo_id는 비워 두거나 숫자 ID여야 합니다."
  }

  validation {
    condition     = var.github_backend_repo == "korus-backend" || var.github_backend_repo_id != "1505523827"
    error_message = "github_backend_repo를 바꿀 때는 새 저장소의 github_backend_repo_id(또는 빈 문자열)도 함께 지정해야 합니다."
  }
}

variable "tfstate_bucket_name" {
  description = "원격 Terraform State S3 버킷 이름 (비워 두면 bootstrap 기본 이름 <project>-tfstate-<계정ID>-<리전> 사용)"
  type        = string
  default     = ""

  validation {
    condition     = var.tfstate_bucket_name == "" || can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.tfstate_bucket_name))
    error_message = "tfstate_bucket_name은 비워 두거나 유효한 S3 버킷 이름이어야 합니다."
  }
}

variable "github_oidc_provider_arn" {
  description = "GitHub Actions OIDC Provider ARN (비워 두면 현재 계정의 표준 GitHub OIDC Provider ARN 사용)"
  type        = string
  default     = ""

  validation {
    condition     = var.github_oidc_provider_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/token\\.actions\\.githubusercontent\\.com$", var.github_oidc_provider_arn))
    error_message = "github_oidc_provider_arn은 비워 두거나 GitHub OIDC Provider ARN 형식이어야 합니다."
  }
}
