# Terraform 린터 설정입니다. 실행은 scripts/iac-scan.sh를 씁니다.
plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# 없는 인스턴스 타입처럼 AWS가 거절할 값을 apply 전에 찾습니다. AWS에는 접속하지 않습니다.
plugin "aws" {
  enabled = true
  version = "0.50.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
