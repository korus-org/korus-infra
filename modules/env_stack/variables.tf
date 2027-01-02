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

# ------------------------------------------------------------------------------
# 앱 ASG, 모니터링 EC2, 경보 (INFRA-008)
# ------------------------------------------------------------------------------
variable "app_subnet_ids" {
  description = "앱 서브넷 ID (shared의 app_subnet_ids 출력값). 앱 ASG는 모든 서브넷에, 모니터링 서버는 primary_availability_zone의 서브넷에 둡니다."
  type        = map(string)

  validation {
    condition     = length(var.app_subnet_ids) >= 2
    error_message = "앱 ASG에는 서로 다른 가용 영역의 앱 서브넷이 2개 이상 필요합니다."
  }

  validation {
    condition     = contains(keys(var.app_subnet_ids), substr(var.primary_availability_zone, -1, 1))
    error_message = "primary_availability_zone에 해당하는 앱 서브넷이 없습니다."
  }
}

variable "app_security_group_id" {
  description = "앱 EC2에 붙일 보안 그룹 ID (shared의 security_group_ids[\"app\"])"
  type        = string
}

variable "monitor_security_group_id" {
  description = "모니터링 EC2에 붙일 보안 그룹 ID (shared의 security_group_ids[\"monitor\"])"
  type        = string
}

variable "deploy_bucket_name" {
  description = "배포 번들 S3 버킷 이름 (shared의 deploy_bucket_name 출력값)"
  type        = string
}

variable "docs_bucket_name" {
  description = "RAG 문서 S3 버킷 이름 (shared의 docs_bucket_name 출력값)"
  type        = string
}

variable "backend_repository_url" {
  description = "백엔드 ECR 저장소 주소 (shared의 backend_repository_url 출력값)"
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+$", var.backend_repository_url))
    error_message = "backend_repository_url은 <계정ID>.dkr.ecr.<리전>.amazonaws.com/<저장소> 형식이어야 합니다."
  }
}

variable "log_group_names" {
  description = "역할별 CloudWatch 로그 그룹 이름 맵 (shared의 log_group_names 출력값)"
  type        = map(string)

  validation {
    condition = !contains(["dev", "demo"], var.environment) || alltrue([
      for role in ["app", "monitoring"] : contains(keys(var.log_group_names), "${var.environment}/${role}")
    ])
    error_message = "log_group_names에는 현재 환경의 app과 monitoring 키가 모두 있어야 합니다."
  }
}

variable "alerts_topic_arn" {
  description = "CloudWatch 경보를 보낼 SNS 토픽 ARN (shared의 alerts_topic_arn 출력값)"
  type        = string
}

variable "ami_id" {
  description = "고정할 Amazon Linux 2023 x86_64 AMI ID. 비워 두면 현재 리전의 최신 AL2023 x86_64 AMI를 SSM 공개 파라미터에서 조회합니다."
  type        = string
  default     = null

  validation {
    condition     = var.ami_id == null || can(regex("^ami-[0-9a-f]{8,17}$", var.ami_id))
    error_message = "ami_id는 null이거나 ami-로 시작하는 유효한 AMI ID여야 합니다."
  }
}

variable "app_instance_type" {
  description = "앱 EC2 인스턴스 타입"
  type        = string
  default     = "t3.micro"
}

variable "monitoring_instance_type" {
  description = "모니터링 EC2 인스턴스 타입 (Prometheus + Grafana + Loki용 2 GiB RAM)"
  type        = string
  default     = "t3.small"
}

variable "app_min_size" {
  description = "앱 ASG 최소 인스턴스 수"
  type        = number
  default     = 1

  validation {
    condition     = var.app_min_size >= 1 && var.app_min_size == floor(var.app_min_size)
    error_message = "app_min_size는 1 이상의 정수여야 합니다."
  }
}

variable "app_desired_capacity" {
  description = "앱 ASG를 처음 만들 때의 인스턴스 수. 이후에는 증설 정책이 바꾸므로 이 값의 변경은 반영되지 않습니다. 수동으로 늘릴 때는 app_min_size를 올립니다."
  type        = number
  default     = 1

  validation {
    condition     = var.app_desired_capacity >= var.app_min_size && var.app_desired_capacity == floor(var.app_desired_capacity)
    error_message = "app_desired_capacity는 app_min_size 이상의 정수여야 합니다."
  }
}

variable "app_max_size" {
  description = "앱 ASG 최대 인스턴스 수"
  type        = number
  default     = 3

  validation {
    condition     = var.app_max_size >= var.app_desired_capacity && var.app_max_size == floor(var.app_max_size)
    error_message = "app_max_size는 app_desired_capacity 이상의 정수여야 합니다."
  }
}

variable "app_scaling_metric" {
  description = "앱 증설 기준. ALBRequestCountPerTarget(대상당 1분 요청 수) 또는 ASGAverageCPUUtilization(평균 CPU %)"
  type        = string
  default     = "ALBRequestCountPerTarget"

  validation {
    condition     = contains(["ALBRequestCountPerTarget", "ASGAverageCPUUtilization"], var.app_scaling_metric)
    error_message = "app_scaling_metric은 ALBRequestCountPerTarget 또는 ASGAverageCPUUtilization이어야 합니다."
  }
}

# 기본값은 실측 전 임시값입니다(대상당 초당 10건). 부하 시험 결과로 바꿉니다.
variable "app_scaling_target_value" {
  description = "앱 증설 기준 목표값. 단위는 app_scaling_metric을 따릅니다."
  type        = number
  default     = 600

  validation {
    condition     = var.app_scaling_target_value > 0
    error_message = "app_scaling_target_value는 0보다 커야 합니다."
  }
}

variable "docker_compose_version" {
  description = "EC2에 설치할 Docker Compose CLI 플러그인 고정 버전"
  type        = string
  default     = "v5.8.1"

  validation {
    condition     = can(regex("^v[0-9]+\\.[0-9]+\\.[0-9]+$", var.docker_compose_version))
    error_message = "docker_compose_version은 v5.8.1 형식이어야 합니다."
  }
}

variable "docker_compose_sha256" {
  description = "docker-compose-linux-x86_64 실행 파일의 고정 SHA-256 체크섬"
  type        = string
  default     = "cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359"

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.docker_compose_sha256))
    error_message = "docker_compose_sha256은 64자리 소문자 16진수여야 합니다."
  }
}
