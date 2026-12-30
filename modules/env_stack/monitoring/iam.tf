# 모니터링 EC2의 최소 권한 IAM 역할입니다. 앱 파라미터, 문서 버킷, DB 시크릿 접근은 허용하지 않습니다.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  aws_region = data.aws_region.current.region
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

resource "aws_iam_role" "monitoring" {
  name               = "${var.name_prefix}-monitoring"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

data "aws_iam_policy_document" "monitoring" {
  # Prometheus ec2_sd_configs가 실행 중인 앱 서버를 태그로 찾기 위해 필요합니다.
  statement {
    sid       = "DiscoverAppInstances"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }

  statement {
    sid     = "ReadMonitoringSecrets"
    actions = ["ssm:GetParameter"]
    resources = [
      "arn:${local.partition}:ssm:${local.aws_region}:${local.account_id}:parameter/${var.project}/${var.environment}/grafana_admin_password",
      "arn:${local.partition}:ssm:${local.aws_region}:${local.account_id}:parameter/${var.project}/${var.environment}/discord_webhook_url",
    ]
  }

  statement {
    sid       = "ReadMonitoringDeployBundles"
    actions   = ["s3:GetObject"]
    resources = ["arn:${local.partition}:s3:::${var.deploy_bucket_name}/${var.environment}/monitoring/*"]
  }

  statement {
    sid       = "ListMonitoringDeployBundles"
    actions   = ["s3:ListBucket"]
    resources = ["arn:${local.partition}:s3:::${var.deploy_bucket_name}"]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${var.environment}/monitoring/*"]
    }
  }

  statement {
    sid = "WriteMonitoringLogs"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["arn:${local.partition}:logs:${local.aws_region}:${local.account_id}:log-group:${var.log_group_name}:*"]
  }
}

resource "aws_iam_role_policy" "monitoring" {
  name   = "${var.name_prefix}-monitoring"
  role   = aws_iam_role.monitoring.id
  policy = data.aws_iam_policy_document.monitoring.json
}

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${var.name_prefix}-monitoring"
  role = aws_iam_role.monitoring.name
}
