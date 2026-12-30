# 값 검증과 기본값은 env_stack의 variables.tf에 있습니다.

variable "name_prefix" {
  description = "리소스 이름 앞에 붙일 <프로젝트>-<환경>"
  type        = string
}

variable "environment" {
  description = "환경 이름. demo는 삭제 보호와 백업을 켜고, dev는 끕니다."
  type        = string
}

variable "subnet_ids" {
  description = "DB 서브넷 ID"
  type        = map(string)
}

variable "security_group_id" {
  description = "RDS에 붙일 보안 그룹 ID"
  type        = string
}

variable "availability_zone" {
  description = "RDS를 둘 가용 영역. 예: ap-southeast-2a"
  type        = string
}

variable "alerts_topic_arn" {
  description = "CloudWatch 경보를 보낼 SNS 토픽 ARN"
  type        = string
}
