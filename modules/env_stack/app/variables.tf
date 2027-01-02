# 값 검증과 기본값은 env_stack의 variables.tf에 있습니다.

variable "name_prefix" {
  description = "리소스 이름 앞에 붙일 <프로젝트>-<환경>"
  type        = string
}

variable "project" {
  description = "프로젝트 식별자. 태그와 Parameter Store 경로에 씁니다."
  type        = string
}

variable "environment" {
  description = "환경 이름 (dev 또는 demo)"
  type        = string
}

variable "ami_id" {
  description = "Amazon Linux 2023 x86_64 AMI ID"
  type        = string
}

variable "instance_type" {
  description = "EC2 인스턴스 타입"
  type        = string
}

variable "subnet_ids" {
  description = "앱 ASG를 둘 앱 서브넷 ID"
  type        = map(string)
}

variable "security_group_id" {
  description = "앱 EC2에 붙일 보안 그룹 ID"
  type        = string
}

variable "min_size" {
  description = "앱 ASG 최소 인스턴스 수"
  type        = number
}

variable "desired_capacity" {
  description = "앱 ASG 희망 인스턴스 수"
  type        = number
}

variable "max_size" {
  description = "앱 ASG 최대 인스턴스 수"
  type        = number
}

variable "target_group_arn" {
  description = "앱 대상 그룹(tg-app) ARN. tg-grafana를 넣으면 안 됩니다."
  type        = string
}

variable "target_group_arn_suffix" {
  description = "경보 지표에 쓸 tg-app ARN 접미사"
  type        = string
}

variable "alb_arn_suffix" {
  description = "경보 지표에 쓸 ALB ARN 접미사"
  type        = string
}

variable "docs_bucket_name" {
  description = "RAG 문서 S3 버킷 이름"
  type        = string
}

variable "backend_repository_url" {
  description = "백엔드 ECR 저장소 주소"
  type        = string
}

variable "loki_url" {
  description = "앱 로그를 보낼 모니터링 서버의 Loki 주소"
  type        = string
}

variable "deploy_bucket_name" {
  description = "배포 번들 S3 버킷 이름"
  type        = string
}

variable "domain_name" {
  description = "서비스 도메인. 예: example.com"
  type        = string
}

variable "log_group_name" {
  description = "이 서버의 CloudWatch 로그 그룹 이름"
  type        = string
}

variable "docker_compose_version" {
  description = "EC2에 설치할 Docker Compose CLI 플러그인 버전"
  type        = string
}

variable "docker_compose_sha256" {
  description = "docker-compose-linux-x86_64 실행 파일의 SHA-256 체크섬"
  type        = string
}

variable "alerts_topic_arn" {
  description = "CloudWatch 경보를 보낼 SNS 토픽 ARN"
  type        = string
}

variable "nat_route_ids" {
  description = "NAT 기본 경로 ID (nat의 route_ids). 값은 쓰지 않고, 경로가 준비된 뒤에 서버를 만들도록 순서만 정합니다."
  type        = list(string)
}

variable "scaling_metric" {
  description = "증설 기준 지표"
  type        = string
}

variable "scaling_target_value" {
  description = "증설 기준 목표값"
  type        = number
}
