# bucket과 region은 init할 때 -backend-config로 넘깁니다(계정 ID를 커밋하지 않습니다).
terraform {
  backend "s3" {
    key          = "demo/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
