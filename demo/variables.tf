variable "aws_region" {
  description = "shared/와 같은 배포 리전"
  type        = string
  default     = "ap-southeast-2"
}

variable "tfstate_bucket_name" {
  description = "shared state를 읽을 버킷 이름 (TF_VAR_tfstate_bucket_name)"
  type        = string
}

variable "enable_rds" {
  description = "RDS 생성 여부. 켠 시간만큼 요금이 나갑니다."
  type        = bool
  default     = false
}

variable "app_min_size" {
  description = "앱 ASG 최소 대수. 수동으로 늘릴 때 올립니다."
  type        = number
  default     = 1
}

variable "ami_id" {
  description = "고정할 AL2023 x86_64 AMI ID. null이면 최신 AMI를 씁니다."
  type        = string
  default     = null
}
