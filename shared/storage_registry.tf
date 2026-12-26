# 환경을 매일 지워도 남아야 하는 파일과 이미지를 보관합니다.

locals {
  # 이름은 network.tf의 S3 엔드포인트 정책과 함께 씁니다.
  buckets = {
    deploy = local.deploy_bucket_name # compose.yaml 등 배포 설정 번들
    docs   = local.docs_bucket_name   # RAG 원본 문서
  }
}

# ------------------------------------------------------------------------------
# 1. S3 버킷 — 비공개, 암호화, 버전 관리, HTTPS 전용
# ------------------------------------------------------------------------------
resource "aws_s3_bucket" "main" {
  for_each = local.buckets

  bucket = each.value
}

resource "aws_s3_bucket_ownership_controls" "main" {
  for_each = aws_s3_bucket.main

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "main" {
  for_each = aws_s3_bucket.main

  bucket = each.value.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "main" {
  for_each = aws_s3_bucket.main

  bucket = each.value.id

  versioning_configuration {
    status = "Enabled"
  }
}

# State 버킷과 같은 이유로 직접 관리하는 KMS 키 대신 S3 관리형 키(SSE-S3)를 씁니다.
#trivy:ignore:AWS-0132
resource "aws_s3_bucket_server_side_encryption_configuration" "main" {
  for_each = aws_s3_bucket.main

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "bucket_tls_only" {
  for_each = local.buckets

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::${each.value}", "arn:aws:s3:::${each.value}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "main" {
  for_each = aws_s3_bucket.main

  bucket = each.value.id
  policy = data.aws_iam_policy_document.bucket_tls_only[each.key].json

  depends_on = [aws_s3_bucket_public_access_block.main]
}

# ------------------------------------------------------------------------------
# 2. ECR — 백엔드 이미지. 서버는 태그가 아니라 다이제스트로 이미지를 받습니다.
# ------------------------------------------------------------------------------

# ECR 기본 암호화(AES256)를 씁니다. 고객 관리 KMS 키는 비용과 권한 관리가 늘어 쓰지 않습니다.
resource "aws_ecr_repository" "backend" {
  name = "${var.project}-backend"

  # 이미 올린 태그를 다른 이미지로 덮어쓰지 못하게 합니다.
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

# 태그가 있는 이미지만 셉니다. "any"로 세면 빌드 한 번에 함께 올라가는
# 플랫폼별 이미지와 빌드 정보까지 세어 롤백할 수 있는 버전이 줄어듭니다.
resource "aws_ecr_lifecycle_policy" "backend" {
  repository = aws_ecr_repository.backend.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 7 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 7
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep the latest 10 tagged images"
        selection = {
          tagStatus      = "tagged"
          tagPatternList = ["*"]
          countType      = "imageCountMoreThan"
          countNumber    = 10
        }
        action = { type = "expire" }
      },
    ]
  })
}
