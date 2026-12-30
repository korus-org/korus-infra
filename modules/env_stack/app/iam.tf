# 앱 EC2의 최소 권한 IAM 역할입니다. DB 마스터 시크릿, Grafana 비밀값, 다른 환경 접근은 허용하지 않습니다.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  aws_region = data.aws_region.current.region

  # 예: 123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/korus-backend → korus-backend
  backend_repository_parts = split("/", var.backend_repository_url)
  backend_repository_name  = join("/", slice(local.backend_repository_parts, 1, length(local.backend_repository_parts)))
  backend_repository_arn   = "arn:${local.partition}:ecr:${local.aws_region}:${local.account_id}:repository/${local.backend_repository_name}"
}

data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    sid     = "AllowEC2AssumeRole"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = "${var.name_prefix}-app"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

data "aws_iam_policy_document" "app" {
  statement {
    sid = "ReadAppParameters"
    actions = [
      "ssm:GetParametersByPath",
      "ssm:GetParameter",
      "ssm:GetParameters",
    ]
    resources = [
      "arn:${local.partition}:ssm:${local.aws_region}:${local.account_id}:parameter/${var.project}/${var.environment}/app",
      "arn:${local.partition}:ssm:${local.aws_region}:${local.account_id}:parameter/${var.project}/${var.environment}/app/*",
    ]
  }

  statement {
    sid       = "ReadBackendImageDigest"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:${local.partition}:ssm:${local.aws_region}:${local.account_id}:parameter/${var.project}/${var.environment}/backend_image_digest"]
  }

  statement {
    sid       = "EcrAuthorizationToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPullBackendImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:GetDownloadUrlForLayer",
      "ecr:BatchGetImage",
    ]
    resources = [local.backend_repository_arn]
  }

  statement {
    sid       = "ReadAppDeployBundles"
    actions   = ["s3:GetObject"]
    resources = ["arn:${local.partition}:s3:::${var.deploy_bucket_name}/${var.environment}/app/*"]
  }

  statement {
    sid       = "ListAppDeployBundles"
    actions   = ["s3:ListBucket"]
    resources = ["arn:${local.partition}:s3:::${var.deploy_bucket_name}"]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.environment}/app/*"]
    }
  }

  statement {
    sid       = "ListDocsBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = ["arn:${local.partition}:s3:::${var.docs_bucket_name}"]
  }

  statement {
    sid = "ReadWriteDocsBucket"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:PutObject",
      "s3:DeleteObject",
    ]
    resources = ["arn:${local.partition}:s3:::${var.docs_bucket_name}/*"]
  }

  statement {
    sid = "WriteAppLogs"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["arn:${local.partition}:logs:${local.aws_region}:${local.account_id}:log-group:${var.log_group_name}:*"]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "${var.name_prefix}-app"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app.json
}

resource "aws_iam_role_policy_attachment" "app_ssm" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "app" {
  name = "${var.name_prefix}-app"
  role = aws_iam_role.app.name
}
