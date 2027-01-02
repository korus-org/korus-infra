terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80.0, < 7.0.0"
    }
  }
}

provider "aws" {
  region = var.aws_region

  # CI 역할이 이 두 태그로 환경을 격리하므로 지우면 안 됩니다.
  default_tags {
    tags = {
      Project     = "korus"
      Environment = "demo"
    }
  }
}
