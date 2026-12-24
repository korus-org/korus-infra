# AWS에 접속하지 않고 plan만 실행해 State 버킷 보호 설정을 확인합니다.
#   terraform init -backend=false && terraform test

provider "aws" {
  region                      = "ap-southeast-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

variables {
  budget_alert_email = "alert@example.com"
}

run "defaults_to_sydney" {
  command = plan

  assert {
    condition     = var.aws_region == "ap-southeast-2"
    error_message = "기본 리전은 shared/와 같은 시드니여야 합니다."
  }

  assert {
    condition     = aws_s3_bucket.tfstate.bucket == "korus-tfstate-123456789012-ap-southeast-2"
    error_message = "State 버킷 이름이 규칙과 다릅니다."
  }
}

run "state_bucket_is_protected" {
  command = plan

  assert {
    condition     = !aws_s3_bucket.tfstate.force_destroy
    error_message = "State 버킷은 기본적으로 비우지 않고 삭제할 수 없어야 합니다."
  }

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.tfstate.block_public_acls,
      aws_s3_bucket_public_access_block.tfstate.block_public_policy,
      aws_s3_bucket_public_access_block.tfstate.ignore_public_acls,
      aws_s3_bucket_public_access_block.tfstate.restrict_public_buckets,
    ])
    error_message = "State 버킷의 퍼블릭 접근 차단 4종을 모두 켜야 합니다."
  }

  assert {
    condition     = aws_s3_bucket_versioning.tfstate.versioning_configuration[0].status == "Enabled"
    error_message = "State 버킷은 버전 관리를 켜야 합니다."
  }

  assert {
    condition     = one(aws_s3_bucket_server_side_encryption_configuration.tfstate.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    error_message = "State 버킷은 서버 측 암호화를 켜야 합니다."
  }

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.tfstate_tls_only.statement :
      s.effect == "Deny" && anytrue([for c in s.condition : c.variable == "aws:SecureTransport" && contains(c.values, "false")])
    ])
    error_message = "HTTP 요청을 거부하는 버킷 정책이 있어야 합니다."
  }
}
