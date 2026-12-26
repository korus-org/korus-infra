# AWS에 접속하지 않고 plan만 실행해 도메인·저장소·관측 기반을 확인합니다.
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
  domain_name = "example.com"
  alert_email = "alert@example.com"
}

run "certificate" {
  command = plan

  assert {
    condition     = aws_acm_certificate.main.domain_name == "example.com" && contains(aws_acm_certificate.main.subject_alternative_names, "*.example.com")
    error_message = "인증서는 도메인과 와일드카드를 모두 포함해야 합니다."
  }

  assert {
    condition     = aws_acm_certificate.main.validation_method == "DNS" && keys(aws_route53_record.acm_validation) == ["example.com"]
    error_message = "DNS 검증 레코드는 중복 없이 하나여야 합니다."
  }
}

run "rejects_url_as_domain" {
  command = plan

  variables {
    domain_name = "https://example.com"
  }

  expect_failures = [var.domain_name]
}

run "buckets_are_private" {
  command = plan

  assert {
    condition = { for key, bucket in aws_s3_bucket.main : key => bucket.bucket } == {
      deploy = "korus-deploy-123456789012-ap-southeast-2"
      docs   = "korus-docs-123456789012-ap-southeast-2"
    }
    error_message = "버킷 이름이 S3 엔드포인트 정책이 허용한 이름과 다릅니다."
  }

  assert {
    condition = length(aws_s3_bucket_public_access_block.main) == 2 && alltrue([
      for block in values(aws_s3_bucket_public_access_block.main) :
      block.block_public_acls && block.block_public_policy && block.ignore_public_acls && block.restrict_public_buckets
    ])
    error_message = "두 버킷 모두 퍼블릭 접근 차단 4종을 켜야 합니다."
  }

  assert {
    condition     = [for v in values(aws_s3_bucket_versioning.main) : v.versioning_configuration[0].status] == ["Enabled", "Enabled"]
    error_message = "두 버킷 모두 버전 관리를 켜야 합니다."
  }

  assert {
    condition     = [for e in values(aws_s3_bucket_server_side_encryption_configuration.main) : one(e.rule).apply_server_side_encryption_by_default[0].sse_algorithm] == ["AES256", "AES256"]
    error_message = "두 버킷 모두 서버 측 암호화를 켜야 합니다."
  }

  assert {
    condition = length(data.aws_iam_policy_document.bucket_tls_only) == 2 && alltrue([
      for key, document in data.aws_iam_policy_document.bucket_tls_only : anytrue([
        for s in jsondecode(document.json).Statement :
        s.Effect == "Deny" && s.Action == "s3:*" && try(s.Condition.Bool["aws:SecureTransport"], "") == "false" &&
        contains(s.Resource, "arn:aws:s3:::${local.buckets[key]}/*")
      ])
    ])
    error_message = "두 버킷 모두 HTTP 요청을 거부해야 합니다."
  }
}

run "image_repository" {
  command = plan

  assert {
    condition     = aws_ecr_repository.backend.name == "korus-backend" && aws_ecr_repository.backend.image_tag_mutability == "IMMUTABLE"
    error_message = "이미지 태그를 덮어쓸 수 없어야 합니다."
  }

  assert {
    condition = [
      for rule in jsondecode(aws_ecr_lifecycle_policy.backend.policy).rules : "${rule.selection.tagStatus}:${rule.selection.countNumber}"
    ] == ["untagged:7", "tagged:10"]
    error_message = "태그 없는 이미지는 7일 뒤 지우고, 태그가 있는 이미지는 최근 10개를 남겨야 합니다."
  }
}

run "observability" {
  command = plan

  assert {
    condition     = [for p in values(aws_ssm_parameter.backend_image_digest) : "${p.name}:${p.type}"] == ["/korus/demo/backend_image_digest:String", "/korus/dev/backend_image_digest:String"]
    error_message = "이미지 다이제스트 파라미터의 경로나 종류가 설계와 다릅니다."
  }

  assert {
    condition     = keys(aws_cloudwatch_log_group.main) == ["demo/app", "demo/monitoring", "dev/app", "dev/monitoring"] && alltrue([for g in values(aws_cloudwatch_log_group.main) : g.retention_in_days == 14])
    error_message = "로그 그룹은 환경·역할별 4개이고 14일만 보관해야 합니다."
  }

  assert {
    condition     = aws_sns_topic.alerts.kms_master_key_id != "alias/aws/sns"
    error_message = "alias/aws/sns로 암호화하면 CloudWatch가 경보를 보내지 못합니다."
  }

  assert {
    condition     = aws_sns_topic_subscription.alerts_email.protocol == "email"
    error_message = "경보 토픽에 이메일 구독이 있어야 합니다."
  }
}
