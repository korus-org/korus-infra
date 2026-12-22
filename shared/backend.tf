# 버킷 이름에 AWS 계정 ID가 들어가므로 공개 저장소에는 key만 둡니다.
# bucket과 region은 backend.hcl(커밋 제외)로 전달합니다. 예시: backend.hcl.example
terraform {
  backend "s3" {
    key          = "shared/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}
