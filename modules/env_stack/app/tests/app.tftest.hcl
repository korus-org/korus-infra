# AWS에 접속하지 않고 plan만 실행해 앱 ASG·IAM·부팅 스크립트·경보를 확인합니다.
#   terraform init -backend=false && terraform test

provider "aws" {
  region                      = "ap-southeast-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

variables {
  name_prefix   = "korus-dev"
  project       = "korus"
  environment   = "dev"
  ami_id        = "ami-0123456789abcdef0"
  instance_type = "t3.micro"

  subnet_ids        = { a = "subnet-0000000000000002a", c = "subnet-0000000000000002c" }
  security_group_id = "sg-0000000000000000b"
  min_size          = 1
  desired_capacity  = 1
  max_size          = 3

  scaling_metric       = "ALBRequestCountPerTarget"
  scaling_target_value = 600

  docs_bucket_name       = "korus-docs-123456789012-ap-southeast-2"
  backend_repository_url = "123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/korus-backend"
  loki_url               = "http://10.42.10.10:3100"

  target_group_arn        = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:targetgroup/app/1111111111111111"
  target_group_arn_suffix = "targetgroup/korus-dev-app/1111111111111111"
  alb_arn_suffix          = "app/korus-dev/1111111111111111"

  domain_name            = "example.com"
  deploy_bucket_name     = "korus-deploy-123456789012-ap-southeast-2"
  log_group_name         = "/korus/dev/app"
  docker_compose_version = "v5.8.1"
  docker_compose_sha256  = "cf2713394ca63900da5d00e0be12045634cea93a504e1ab2f2ae24eed7f2d359"
  alerts_topic_arn       = "arn:aws:sns:ap-southeast-2:123456789012:korus-alerts"
  nat_route_ids          = ["r-rtb-0000000000000000a1080289494", "r-rtb-0000000000000000c1080289494"]
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_resource {
  target          = aws_launch_template.app
  override_during = plan
  values = {
    id             = "lt-00000000000000001"
    latest_version = 1
  }
}

run "app_launch_template_and_asg" {
  command = plan

  assert {
    condition = (
      aws_launch_template.app.image_id == "ami-0123456789abcdef0" &&
      aws_launch_template.app.instance_type == "t3.micro" &&
      aws_launch_template.app.credit_specification[0].cpu_credits == "standard"
    )
    error_message = "앱 Launch Template은 AL2023 AMI, t3.micro, cpu_credits=standard여야 합니다."
  }

  assert {
    condition = (
      aws_launch_template.app.metadata_options[0].http_endpoint == "enabled" &&
      aws_launch_template.app.metadata_options[0].http_tokens == "required" &&
      aws_launch_template.app.metadata_options[0].http_put_response_hop_limit == 2
    )
    error_message = "앱 서버는 IMDSv2 필수와 hop_limit=2를 적용해야 합니다."
  }

  assert {
    condition = (
      aws_launch_template.app.block_device_mappings[0].device_name == "/dev/xvda" &&
      aws_launch_template.app.block_device_mappings[0].ebs[0].volume_type == "gp3" &&
      aws_launch_template.app.block_device_mappings[0].ebs[0].volume_size == 8 &&
      aws_launch_template.app.block_device_mappings[0].ebs[0].encrypted == "true" &&
      aws_launch_template.app.block_device_mappings[0].ebs[0].delete_on_termination == "true"
    )
    error_message = "앱 루트 볼륨은 암호화된 8GB gp3이고 종료 시 삭제되어야 합니다."
  }

  assert {
    condition = (
      aws_launch_template.app.network_interfaces[0].associate_public_ip_address == "false" &&
      toset(aws_launch_template.app.network_interfaces[0].security_groups) == toset(["sg-0000000000000000b"])
    )
    error_message = "앱 서버에는 공인 IP를 주지 않고 앱 전용 보안 그룹만 붙여야 합니다."
  }

  assert {
    condition = (
      aws_autoscaling_group.app.min_size == 1 &&
      aws_autoscaling_group.app.desired_capacity == 1 &&
      aws_autoscaling_group.app.max_size == 3 &&
      toset(aws_autoscaling_group.app.vpc_zone_identifier) == toset(["subnet-0000000000000002a", "subnet-0000000000000002c"]) &&
      aws_autoscaling_group.app.health_check_type == "ELB" &&
      aws_autoscaling_group.app.health_check_grace_period == 300 &&
      aws_autoscaling_group.app.default_instance_warmup == 180
    )
    error_message = "앱 ASG는 두 앱 서브넷에 1·1·3, ELB 상태 검사(유예 300초·준비 180초)로 구성해야 합니다."
  }

  assert {
    condition     = toset(aws_autoscaling_group.app.target_group_arns) == toset([var.target_group_arn])
    error_message = "앱 ASG에는 tg-app만 연결해야 합니다(tg-grafana 연결 금지)."
  }

  assert {
    condition     = aws_autoscaling_group.app.launch_template[0].version != "$Latest" && aws_autoscaling_group.app.launch_template[0].version != "$Default"
    error_message = "앱 ASG는 숫자 Launch Template 버전을 고정해야 합니다."
  }

  assert {
    condition = {
      for t in aws_autoscaling_group.app.tag : t.key => "${t.value}:${t.propagate_at_launch}"
      } == {
      Name        = "korus-dev-app:true"
      Project     = "korus:true"
      Environment = "dev:true"
      Role        = "app:true"
    }
    error_message = "ASG는 Prometheus와 ssm-deploy.sh가 찾는 Project·Environment·Role·Name 태그를 인스턴스에 전파해야 합니다."
  }
}

run "iam_least_privilege" {
  command = plan

  assert {
    condition     = aws_iam_role_policy_attachment.app_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "Session Manager와 Run Command를 위한 AmazonSSMManagedInstanceCore가 필요합니다."
  }

  # 앱 역할: /korus/dev/app/*, backend_image_digest, ECR, 배포 번들(dev/app/*), 문서 버킷, dev/app 로그만 허용
  assert {
    condition = (
      !strcontains(data.aws_iam_policy_document.app.json, "secretsmanager:") &&
      !strcontains(data.aws_iam_policy_document.app.json, "grafana_admin_password") &&
      !strcontains(data.aws_iam_policy_document.app.json, "discord_webhook_url") &&
      !strcontains(data.aws_iam_policy_document.app.json, "ec2:DescribeInstances") &&
      !strcontains(data.aws_iam_policy_document.app.json, ":parameter/korus/dev/*\"") &&
      !strcontains(data.aws_iam_policy_document.app.json, "/korus/demo/") &&
      !strcontains(data.aws_iam_policy_document.app.json, "dev/monitoring/")
    )
    error_message = "앱 IAM 역할에는 DB 마스터 시크릿, Grafana 비밀값, EC2 조회, 다른 환경·역할 권한을 주면 안 됩니다."
  }

  assert {
    condition = (
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:ssm:ap-southeast-2:123456789012:parameter/korus/dev/app/*") &&
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:ssm:ap-southeast-2:123456789012:parameter/korus/dev/backend_image_digest") &&
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:ecr:ap-southeast-2:123456789012:repository/korus-backend") &&
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:s3:::korus-deploy-123456789012-ap-southeast-2/dev/app/*") &&
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:s3:::korus-docs-123456789012-ap-southeast-2/*") &&
      strcontains(data.aws_iam_policy_document.app.json, "arn:aws:logs:ap-southeast-2:123456789012:log-group:/korus/dev/app:*")
    )
    error_message = "앱 IAM 역할에 필수 파라미터·ECR·배포 번들·문서 버킷·로그 그룹 권한이 빠져 있습니다."
  }
}

run "user_data_script" {
  command = plan

  # EC2 사용자 데이터 한도(16KB)를 넘지 않도록 gzip 압축 크기를 검증합니다.
  assert {
    condition     = length(aws_launch_template.app.user_data) < 16384
    error_message = "압축한 사용자 데이터가 EC2 16KB 제한을 초과했습니다."
  }

  assert {
    condition = (
      strcontains(local.app_user_data, "KORUS_ENV=dev") &&
      strcontains(local.app_user_data, "KORUS_ROLE=app") &&
      strcontains(local.app_user_data, "AWS_REGION=ap-southeast-2") &&
      strcontains(local.app_user_data, "DOMAIN_NAME=example.com") &&
      strcontains(local.app_user_data, "DEPLOY_BUCKET=korus-deploy-123456789012-ap-southeast-2") &&
      strcontains(local.app_user_data, "BACKEND_REPOSITORY_URL=123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/korus-backend") &&
      strcontains(local.app_user_data, "LOKI_URL=http://10.42.10.10:3100") &&
      strcontains(local.app_user_data, "UVICORN_TIMEOUT_KEEP_ALIVE=130") &&
      strcontains(local.app_user_data, "/swapfile") &&
      strcontains(local.app_user_data, "\"log-driver\": \"json-file\"") &&
      strcontains(local.app_user_data, "sha256sum -c -") &&
      strcontains(local.app_user_data, "/usr/local/lib/docker/cli-plugins/docker-compose") &&
      strcontains(local.app_user_data, "X-aws-ec2-metadata-token-ttl-seconds") &&
      strcontains(local.app_user_data, "/usr/local/bin/korus-server-deploy.sh deploy") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.app_user_data)[0], "GRAFANA_ADMIN_PASSWORD") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.app_user_data)[0], "DISCORD_WEBHOOK_URL") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.app_user_data)[0], "DATABASE_URL")
    )
    error_message = "앱 부팅 스크립트의 환경 설정, 스왑, Docker/Compose 고정 설치, IMDSv2, 배포 호출이 설계와 다릅니다."
  }
}

run "alarms" {
  command = plan

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.treat_missing_data == "breaching" &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.dimensions["TargetGroup"] == var.target_group_arn_suffix &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.alarm_actions == toset([var.alerts_topic_arn]) &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.ok_actions == toset([var.alerts_topic_arn])
    )
    error_message = "tg-app 정상 대상 0개 경보는 지표 누락 시에도 SNS로 알려야 합니다."
  }
}

run "demo_iam_uses_demo_paths" {
  command = plan

  variables {
    name_prefix    = "korus-demo"
    environment    = "demo"
    log_group_name = "/korus/demo/app"
  }

  assert {
    condition     = strcontains(data.aws_iam_policy_document.app.json, "/korus/demo/app/*") && !strcontains(data.aws_iam_policy_document.app.json, "/korus/dev/")
    error_message = "demo 환경의 IAM 역할은 demo 경로만 허용하고 dev 경로를 포함하지 않아야 합니다."
  }
}

run "scaling_by_request_count" {
  command = plan

  assert {
    condition = (
      aws_autoscaling_policy.app_target_tracking.policy_type == "TargetTrackingScaling" &&
      aws_autoscaling_policy.app_target_tracking.target_tracking_configuration[0].target_value == 600 &&
      aws_autoscaling_policy.app_target_tracking.target_tracking_configuration[0].predefined_metric_specification[0].predefined_metric_type == "ALBRequestCountPerTarget" &&
      aws_autoscaling_policy.app_target_tracking.target_tracking_configuration[0].predefined_metric_specification[0].resource_label == "app/korus-dev/1111111111111111/targetgroup/korus-dev-app/1111111111111111"
    )
    error_message = "요청 수 기준 정책은 tg-app의 대상당 요청 수를 추적해야 합니다."
  }
}

run "scaling_by_cpu" {
  command = plan

  variables {
    scaling_metric       = "ASGAverageCPUUtilization"
    scaling_target_value = 50
  }

  assert {
    condition     = aws_autoscaling_policy.app_target_tracking.target_tracking_configuration[0].predefined_metric_specification[0].resource_label == null
    error_message = "CPU 기준 정책에는 resource_label을 넣으면 안 됩니다."
  }
}
