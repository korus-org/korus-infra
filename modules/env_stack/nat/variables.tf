# 값 검증과 기본값은 env_stack의 variables.tf에 있습니다.

variable "name_prefix" {
  description = "리소스 이름 앞에 붙일 <프로젝트>-<환경>"
  type        = string
}

variable "subnet_id" {
  description = "NAT Gateway를 둘 퍼블릭 서브넷 ID"
  type        = string
}

variable "route_table_ids" {
  description = "NAT 기본 경로를 추가할 앱 라우팅 테이블 ID"
  type        = map(string)
}
