# 앱 EC2(Launch Template + Auto Scaling Group)입니다.
# ASG에는 tg-app만 연결해 Grafana 장애가 API 서버 교체로 번지지 않게 합니다.

locals {
  server_deploy_script = trimspace(file("${path.module}/../../../scripts/server-deploy.sh"))

  app_user_data = templatefile("${path.module}/templates/user_data_app.sh.tftpl", {
    environment            = var.environment
    aws_region             = local.aws_region
    domain_name            = var.domain_name
    deploy_bucket_name     = var.deploy_bucket_name
    backend_repository_url = var.backend_repository_url
    loki_url               = var.loki_url
    docker_compose_version = var.docker_compose_version
    docker_compose_sha256  = var.docker_compose_sha256
    server_deploy_script   = local.server_deploy_script
  })
}

# ------------------------------------------------------------------------------
# 앱 Launch Template과 Auto Scaling Group (t3.micro, 1·1·3)
# ------------------------------------------------------------------------------
resource "aws_launch_template" "app" {
  name_prefix            = "${var.name_prefix}-app-"
  image_id               = var.ami_id
  instance_type          = var.instance_type
  update_default_version = true
  user_data              = base64gzip(local.app_user_data)

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  network_interfaces {
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = [var.security_group_id]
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
      Name        = "${var.name_prefix}-app"
      Project     = var.project
      Environment = var.environment
      Role        = "app"
    }
  }

  tag_specifications {
    resource_type = "volume"

    tags = {
      Name        = "${var.name_prefix}-app"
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
  name                      = "${var.name_prefix}-app"
  vpc_zone_identifier       = values(var.subnet_ids)
  min_size                  = var.min_size
  desired_capacity          = var.desired_capacity
  max_size                  = var.max_size
  health_check_type         = "ELB"
  health_check_grace_period = 300
  default_instance_warmup   = 180

  # tg-app만 연결합니다. tg-grafana를 함께 붙이면 Grafana 장애가 API 서버 교체로 번집니다.
  target_group_arns = [var.target_group_arn]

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
      Name        = "${var.name_prefix}-app"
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

  # 증설 정책이 바꾼 대수를 apply가 되돌리지 않게 합니다.
  # 수동으로 대수를 올릴 때는 min_size를 올립니다.
  lifecycle {
    ignore_changes = [desired_capacity]
  }

  # NAT 기본 경로와 IAM 정책이 준비된 뒤에 서버를 띄워 부팅 스크립트가 실패하지 않게 합니다.
  depends_on = [
    var.nat_route_ids,
    aws_iam_role_policy.app,
    aws_iam_role_policy_attachment.app_ssm,
  ]
}

# ------------------------------------------------------------------------------
# 목표 추적 증설 정책: 지표가 목표값을 넘으면 늘리고, 내려가면 줄입니다.
# ------------------------------------------------------------------------------
resource "aws_autoscaling_policy" "app_target_tracking" {
  name                   = "${var.name_prefix}-app-target-tracking"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    target_value = var.scaling_target_value

    predefined_metric_specification {
      predefined_metric_type = var.scaling_metric

      # ALB 요청 수 지표만 어느 대상 그룹인지 지정해야 합니다.
      resource_label = var.scaling_metric == "ALBRequestCountPerTarget" ? "${var.alb_arn_suffix}/${var.target_group_arn_suffix}" : null
    }
  }
}
