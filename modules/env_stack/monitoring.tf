# ASG 밖의 전용 모니터링 EC2(t3.small · Prometheus + Grafana + Loki)와 최소 권한 IAM 역할입니다.
# NAT Gateway와 같은 기본 가용 영역(AZ A)에 두고 tg-grafana에만 등록합니다.

locals {
  monitoring_user_data = templatefile("${path.module}/templates/user_data_monitoring.sh.tftpl", {
    environment            = var.environment
    aws_region             = local.aws_region
    domain_name            = var.domain_name
    deploy_bucket_name     = var.deploy_bucket_name
    docker_compose_version = var.docker_compose_version
    docker_compose_sha256  = var.docker_compose_sha256
    server_deploy_script   = local.server_deploy_script
  })
}

# ------------------------------------------------------------------------------
# 모니터링 EC2 IAM 역할 — 앱 파라미터, 문서 버킷, DB 시크릿 접근은 허용하지 않습니다.
# ------------------------------------------------------------------------------
resource "aws_iam_role" "monitoring" {
  name               = "${local.name_prefix}-monitoring"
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
    resources = ["arn:${local.partition}:logs:${local.aws_region}:${local.account_id}:log-group:${local.monitoring_log_group_name}:*"]
  }
}

resource "aws_iam_role_policy" "monitoring" {
  name   = "${local.name_prefix}-monitoring"
  role   = aws_iam_role.monitoring.id
  policy = data.aws_iam_policy_document.monitoring.json
}

resource "aws_iam_role_policy_attachment" "monitoring_ssm" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${local.name_prefix}-monitoring"
  role = aws_iam_role.monitoring.name
}

# ------------------------------------------------------------------------------
# 모니터링 EC2 (t3.small, AZ A, 16GB 암호화 gp3, tg-grafana 등록)
# ------------------------------------------------------------------------------
resource "aws_instance" "monitoring" {
  ami                         = local.ami_id
  instance_type               = var.monitoring_instance_type
  subnet_id                   = var.app_subnet_ids[local.primary_az_suffix]
  vpc_security_group_ids      = [var.monitor_security_group_id]
  associate_public_ip_address = false
  iam_instance_profile        = aws_iam_instance_profile.monitoring.name
  user_data_base64            = base64gzip(local.monitoring_user_data)
  user_data_replace_on_change = false

  # Prometheus(3일)·Loki(7일) 볼륨과 Docker 이미지가 함께 들어가므로 16GB 암호화 gp3를 씁니다.
  root_block_device {
    volume_type           = "gp3"
    volume_size           = 16
    encrypted             = true
    delete_on_termination = true
  }

  credit_specification {
    cpu_credits = "standard"
  }

  # Prometheus 컨테이너가 IMDSv2에서 리전과 IAM 자격 증명을 읽으므로 hop limit은 2여야 합니다.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  tags = {
    Name        = "${local.name_prefix}-monitoring"
    Project     = var.project
    Environment = var.environment
    Role        = "monitoring"
  }

  # NAT 기본 경로와 IAM 정책이 준비된 뒤에 서버를 띄워 부팅 스크립트가 실패하지 않게 합니다.
  depends_on = [
    aws_route.app_to_internet,
    aws_iam_role_policy.monitoring,
    aws_iam_role_policy_attachment.monitoring_ssm,
  ]
}

resource "aws_lb_target_group_attachment" "grafana" {
  target_group_arn = aws_lb_target_group.grafana.arn
  target_id        = aws_instance.monitoring.id
  port             = 3000
}
