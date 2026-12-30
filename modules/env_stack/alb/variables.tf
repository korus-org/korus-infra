# 값 검증과 기본값은 env_stack의 variables.tf에 있습니다.

variable "name_prefix" {
  description = "리소스 이름 앞에 붙일 <프로젝트>-<환경>"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "public_subnet_ids" {
  description = "ALB를 둘 퍼블릭 서브넷 ID"
  type        = map(string)
}

variable "security_group_id" {
  description = "ALB에 붙일 보안 그룹 ID"
  type        = string
}

variable "domain_name" {
  description = "api, monitor, worker를 붙일 도메인. 예: example.com"
  type        = string
}

variable "route53_zone_id" {
  description = "domain_name의 Route 53 호스팅 영역 ID"
  type        = string
}

variable "acm_certificate_arn" {
  description = "*.<도메인>을 포함한 ACM 인증서 ARN"
  type        = string
}

variable "enable_monitor_ingress" {
  description = "monitor.<도메인>으로 Grafana를 외부에 공개할지 여부"
  type        = bool
}

variable "enable_worker_mtls" {
  description = "집 노트북 워커용 worker.<도메인>:8443 생성 여부"
  type        = bool
}

variable "worker_ca_bundle_bucket" {
  description = "워커 CA 인증서(PEM)가 있는 S3 버킷 이름. 워커를 끄면 null입니다."
  type        = string
}

variable "worker_ca_bundle_key" {
  description = "CA 인증서 파일의 S3 키. 워커를 끄면 null입니다."
  type        = string
}

variable "worker_ingress_cidrs" {
  description = "8443에 접속할 수 있는 주소 대역"
  type        = list(string)
}
