# 앱 EC2(Launch Template + Auto Scaling Group)와 최소 권한 IAM 역할입니다.
# ASG에는 tg-app만 연결해 Grafana 장애가 API 서버 교체로 번지지 않게 합니다.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

# ami_id를 지정하지 않으면 현재 리전의 최신 Amazon Linux 2023 x86_64 AMI를 조회합니다.
data "aws_ssm_parameter" "al2023_ami" {
  count = var.ami_id == null ? 1 : 0

  name            = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
  with_decryption = false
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

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  aws_region = data.aws_region.current.region

  ami_id = var.ami_id != null ? var.ami_id : nonsensitive(data.aws_ssm_parameter.al2023_ami[0].value)

  # 예: 123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/korus-backend → korus-backend
  backend_repository_parts = split("/", var.backend_repository_url)
  backend_repository_name  = join("/", slice(local.backend_repository_parts, 1, length(local.backend_repository_parts)))
  backend_repository_arn   = "arn:${local.partition}:ecr:${local.aws_region}:${local.account_id}:repository/${local.backend_repository_name}"

  app_log_group_name        = var.log_group_names["${var.environment}/app"]
  monitoring_log_group_name = var.log_group_names["${var.environment}/monitoring"]

  server_deploy_script = trimspace(file("${path.module}/../../scripts/server-deploy.sh"))

  app_user_data = templatefile("${path.module}/templates/user_data_app.sh.tftpl", {
    environment            = var.environment
    aws_region             = local.aws_region
    domain_name            = var.domain_name
    deploy_bucket_name     = var.deploy_bucket_name
    backend_repository_url = var.backend_repository_url
    loki_url               = "http://${aws_instance.monitoring.private_ip}:3100"
    docker_compose_version = var.docker_compose_version
    docker_compose_sha256  = var.docker_compose_sha256
    server_deploy_script   = local.server_deploy_script
  })
}

# ------------------------------------------------------------------------------
# 앱 EC2 IAM 역할 — DB 마스터 시크릿, Grafana 비밀값, 다른 환경 접근은 허용하지 않습니다.
# ------------------------------------------------------------------------------
resource "aws_iam_role" "app" {
  name               = "${local.name_prefix}-app"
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
    resources = ["arn:${local.partition}:logs:${local.aws_region}:${local.account_id}:log-group:${local.app_log_group_name}:*"]
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "${local.name_prefix}-app"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app.json
}

resource "aws_iam_role_policy_attachment" "app_ssm" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "app" {
  name = "${local.name_prefix}-app"
  role = aws_iam_role.app.name
}

# ------------------------------------------------------------------------------
# 앱 Launch Template과 Auto Scaling Group (t3.micro, 1·1·3)
# ------------------------------------------------------------------------------
resource "aws_launch_template" "app" {
  name_prefix            = "${local.name_prefix}-app-"
  image_id               = local.ami_id
  instance_type          = var.app_instance_type
  update_default_version = true
  user_data              = base64gzip(local.app_user_data)

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = [var.app_security_group_id]
  }

  # 컨테이너 환경 변수가 호스트 디스크에 남으므로 루트 볼륨을 반드시 암호화합니다.
  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_type           = "gp3"
      volume_size           = 8
      encrypted             = true
      delete_on_termination = true
    }
  }

  # t3 기본값 unlimited는 24시간 평균 CPU 초과 시 추가 요금이 나오므로 standard로 고정합니다.
  credit_specification {
    cpu_credits = "standard"
  }

  # IMDSv2를 강제하고 Docker 컨테이너에서 인스턴스 메타데이터를 쓸 수 있게 hop limit을 2로 둡니다.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  tag_specifications {
    resource_type = "instance"

    tags = {
      Name        = "${local.name_prefix}-app"
      Project     = var.project
      Environment = var.environment
      Role        = "app"
    }
  }

  tag_specifications {
    resource_type = "volume"

    tags = {
      Name        = "${local.name_prefix}-app"
      Project     = var.project
      Environment = var.environment
      Role        = "app"
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_autoscaling_group" "app" {
  name                      = "${local.name_prefix}-app"
  vpc_zone_identifier       = values(var.app_subnet_ids)
  min_size                  = var.app_min_size
  desired_capacity          = var.app_desired_capacity
  max_size                  = var.app_max_size
  health_check_type         = "ELB"
  health_check_grace_period = 300
  default_instance_warmup   = 180

  # tg-app만 연결합니다. tg-grafana를 함께 붙이면 Grafana 장애가 API 서버 교체로 번집니다.
  target_group_arns = [aws_lb_target_group.app.arn]

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 200
      instance_warmup        = 180
    }
  }

  # provider의 default_tags는 ASG가 만든 인스턴스에 자동 전파되지 않으므로 명시합니다.
  # Prometheus(Project, Role)와 ssm-deploy.sh(Project, Environment, Role)가 이 태그로 서버를 찾습니다.
  dynamic "tag" {
    for_each = {
      Name        = "${local.name_prefix}-app"
      Project     = var.project
      Environment = var.environment
      Role        = "app"
    }

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  # NAT 기본 경로와 IAM 정책이 준비된 뒤에 서버를 띄워 부팅 스크립트가 실패하지 않게 합니다.
  depends_on = [
    aws_route.app_to_internet,
    aws_iam_role_policy.app,
    aws_iam_role_policy_attachment.app_ssm,
  ]
}
