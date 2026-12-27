# AWS에 접속하지 않고 plan만 실행해 앱 ASG·모니터링 EC2·IAM·부팅 스크립트·경보를 확인합니다.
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
  environment               = "dev"
  db_subnet_ids             = { a = "subnet-0000000000000000a", c = "subnet-0000000000000000c" }
  db_security_group_id      = "sg-0000000000000000d"
  primary_availability_zone = "ap-southeast-2a"

  vpc_id                    = "vpc-00000000000000000"
  public_subnet_ids         = { a = "subnet-0000000000000001a", c = "subnet-0000000000000001c" }
  app_subnet_ids            = { a = "subnet-0000000000000002a", c = "subnet-0000000000000002c" }
  app_route_table_ids       = { a = "rtb-0000000000000000a", c = "rtb-0000000000000000c" }
  alb_security_group_id     = "sg-0000000000000000a"
  app_security_group_id     = "sg-0000000000000000b"
  monitor_security_group_id = "sg-0000000000000000c"
  deploy_bucket_name        = "korus-deploy-123456789012-ap-southeast-2"
  docs_bucket_name          = "korus-docs-123456789012-ap-southeast-2"
  backend_repository_url    = "123456789012.dkr.ecr.ap-southeast-2.amazonaws.com/korus-backend"
  log_group_names = {
    "dev/app"         = "/korus/dev/app"
    "dev/monitoring"  = "/korus/dev/monitoring"
    "demo/app"        = "/korus/demo/app"
    "demo/monitoring" = "/korus/demo/monitoring"
  }
  alerts_topic_arn    = "arn:aws:sns:ap-southeast-2:123456789012:korus-alerts"
  domain_name         = "example.com"
  route53_zone_id     = "Z0000000000000000000"
  acm_certificate_arn = "arn:aws:acm:ap-southeast-2:123456789012:certificate/00000000-0000-0000-0000-000000000000"
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = data.aws_ssm_parameter.al2023_ami
  values = { value = "ami-0123456789abcdef0" }
}

override_resource {
  target          = aws_lb.main
  override_during = plan
  values = {
    arn        = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:loadbalancer/app/korus-dev/1111111111111111"
    arn_suffix = "app/korus-dev/1111111111111111"
  }
}

override_resource {
  target          = aws_lb_target_group.app
  override_during = plan
  values = {
    arn        = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:targetgroup/app/1111111111111111"
    arn_suffix = "targetgroup/korus-dev-app/1111111111111111"
  }
}

override_resource {
  target          = aws_lb_target_group.grafana
  override_during = plan
  values = {
    arn        = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:targetgroup/grafana/2222222222222222"
    arn_suffix = "targetgroup/korus-dev-grafana/2222222222222222"
  }
}

override_resource {
  target          = aws_instance.monitoring
  override_during = plan
  values = {
    id         = "i-00000000000000001"
    private_ip = "10.42.10.10"
  }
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
    condition     = toset(aws_autoscaling_group.app.target_group_arns) == toset([aws_lb_target_group.app.arn])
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

run "monitoring_instance_and_target" {
  command = plan

  assert {
    condition = (
      aws_instance.monitoring.ami == "ami-0123456789abcdef0" &&
      aws_instance.monitoring.instance_type == "t3.small" &&
      aws_instance.monitoring.subnet_id == "subnet-0000000000000002a" &&
      !aws_instance.monitoring.associate_public_ip_address &&
      toset(aws_instance.monitoring.vpc_security_group_ids) == toset(["sg-0000000000000000c"]) &&
      aws_instance.monitoring.credit_specification[0].cpu_credits == "standard"
    )
    error_message = "모니터링 서버는 AZ A의 앱 서브넷에 공인 IP 없는 t3.small(sg-monitor, standard)로 만들어야 합니다."
  }

  assert {
    condition = (
      aws_instance.monitoring.metadata_options[0].http_endpoint == "enabled" &&
      aws_instance.monitoring.metadata_options[0].http_tokens == "required" &&
      aws_instance.monitoring.metadata_options[0].http_put_response_hop_limit == 2
    )
    error_message = "모니터링 서버는 IMDSv2 필수와 hop_limit=2를 적용해야 합니다."
  }

  assert {
    condition = (
      aws_instance.monitoring.root_block_device[0].volume_type == "gp3" &&
      aws_instance.monitoring.root_block_device[0].volume_size == 16 &&
      aws_instance.monitoring.root_block_device[0].encrypted &&
      aws_instance.monitoring.root_block_device[0].delete_on_termination
    )
    error_message = "모니터링 루트 볼륨은 암호화된 16GB gp3이고 종료 시 삭제되어야 합니다."
  }

  assert {
    condition = (
      aws_instance.monitoring.tags["Project"] == "korus" &&
      aws_instance.monitoring.tags["Environment"] == "dev" &&
      aws_instance.monitoring.tags["Role"] == "monitoring"
    )
    error_message = "모니터링 서버에 Project·Environment·Role 태그가 있어야 합니다."
  }

  assert {
    condition = (
      aws_lb_target_group_attachment.grafana.target_group_arn == aws_lb_target_group.grafana.arn &&
      aws_lb_target_group_attachment.grafana.target_id == aws_instance.monitoring.id &&
      aws_lb_target_group_attachment.grafana.port == 3000
    )
    error_message = "모니터링 서버는 tg-grafana(3000)에 등록해야 합니다."
  }
}

run "iam_least_privilege_separation" {
  command = plan

  assert {
    condition = (
      aws_iam_role_policy_attachment.app_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" &&
      aws_iam_role_policy_attachment.monitoring_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    )
    error_message = "두 서버 역할 모두 Session Manager와 Run Command를 위한 AmazonSSMManagedInstanceCore가 필요합니다."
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

  # 모니터링 역할: ec2:DescribeInstances, grafana_admin_password, discord_webhook_url, dev/monitoring/*, dev/monitoring 로그만 허용
  assert {
    condition = (
      strcontains(data.aws_iam_policy_document.monitoring.json, "ec2:DescribeInstances") &&
      strcontains(data.aws_iam_policy_document.monitoring.json, "arn:aws:ssm:ap-southeast-2:123456789012:parameter/korus/dev/grafana_admin_password") &&
      strcontains(data.aws_iam_policy_document.monitoring.json, "arn:aws:ssm:ap-southeast-2:123456789012:parameter/korus/dev/discord_webhook_url") &&
      strcontains(data.aws_iam_policy_document.monitoring.json, "arn:aws:s3:::korus-deploy-123456789012-ap-southeast-2/dev/monitoring/*") &&
      strcontains(data.aws_iam_policy_document.monitoring.json, "arn:aws:logs:ap-southeast-2:123456789012:log-group:/korus/dev/monitoring:*")
    )
    error_message = "모니터링 IAM 역할에 EC2 조회·Grafana/Discord 비밀값·모니터링 번들·로그 그룹 권한이 빠져 있습니다."
  }

  assert {
    condition = (
      !strcontains(data.aws_iam_policy_document.monitoring.json, "secretsmanager:") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "korus-docs-") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "ecr:") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "backend_image_digest") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/dev/app") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/demo/") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "dev/app/")
    )
    error_message = "모니터링 IAM 역할에는 DB 시크릿, 문서 버킷, ECR, 앱 파라미터·번들, 다른 환경 권한을 주면 안 됩니다."
  }
}

run "user_data_scripts" {
  command = plan

  # EC2 사용자 데이터 한도(16KB)를 넘지 않도록 gzip 압축 크기를 검증합니다.
  assert {
    condition     = length(aws_launch_template.app.user_data) < 16384 && length(aws_instance.monitoring.user_data_base64) < 16384
    error_message = "압축한 사용자 데이터가 EC2 16KB 제한에 너무 가깝거나 초과했습니다."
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

  assert {
    condition = (
      strcontains(local.monitoring_user_data, "KORUS_ENV=dev") &&
      strcontains(local.monitoring_user_data, "KORUS_ROLE=monitoring") &&
      strcontains(local.monitoring_user_data, "AWS_REGION=ap-southeast-2") &&
      strcontains(local.monitoring_user_data, "DOMAIN_NAME=example.com") &&
      strcontains(local.monitoring_user_data, "DEPLOY_BUCKET=korus-deploy-123456789012-ap-southeast-2") &&
      strcontains(local.monitoring_user_data, "/swapfile") &&
      strcontains(local.monitoring_user_data, "\"log-driver\": \"json-file\"") &&
      strcontains(local.monitoring_user_data, "sha256sum -c -") &&
      strcontains(local.monitoring_user_data, "/usr/local/bin/korus-server-deploy.sh deploy") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.monitoring_user_data)[0], "LOKI_URL=") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.monitoring_user_data)[0], "BACKEND_REPOSITORY_URL=") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.monitoring_user_data)[0], "GRAFANA_ADMIN_PASSWORD") &&
      !strcontains(split("__KORUS_SERVER_DEPLOY_EOF__", local.monitoring_user_data)[0], "DISCORD_WEBHOOK_URL")
    )
    error_message = "모니터링 부팅 스크립트의 환경 설정이 설계와 다릅니다."
  }
}

run "cloudwatch_alarms_default" {
  command = plan

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.treat_missing_data == "breaching" &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.dimensions["TargetGroup"] == aws_lb_target_group.app.arn_suffix &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.alarm_actions == toset([var.alerts_topic_arn]) &&
      aws_cloudwatch_metric_alarm.app_no_healthy_targets.ok_actions == toset([var.alerts_topic_arn])
    )
    error_message = "tg-app 정상 대상 0개 경보는 지표 누락 시에도 SNS로 알려야 합니다."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.monitoring_status_check.metric_name == "StatusCheckFailed" &&
      aws_cloudwatch_metric_alarm.monitoring_status_check.treat_missing_data == "breaching" &&
      aws_cloudwatch_metric_alarm.monitoring_status_check.dimensions["InstanceId"] == aws_instance.monitoring.id &&
      aws_cloudwatch_metric_alarm.monitoring_status_check.alarm_actions == toset([var.alerts_topic_arn]) &&
      aws_cloudwatch_metric_alarm.monitoring_status_check.ok_actions == toset([var.alerts_topic_arn])
    )
    error_message = "모니터링 EC2 상태 검사 경보는 서버 중단으로 지표가 끊겨도 SNS로 알려야 합니다."
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.grafana_unhealthy) == 1 &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].treat_missing_data == "breaching" &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].dimensions["TargetGroup"] == aws_lb_target_group.grafana.arn_suffix &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].alarm_actions == toset([var.alerts_topic_arn]) &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].ok_actions == toset([var.alerts_topic_arn])
    )
    error_message = "tg-grafana 비정상 경보는 지표 누락 시에도 SNS로 알려야 합니다."
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.rds_free_storage_low) == 0 && length(aws_cloudwatch_metric_alarm.rds_cpu_credit_low) == 0
    error_message = "enable_rds = false이면 RDS 경보를 만들지 않아야 합니다."
  }
}

run "alarms_follow_toggles" {
  command = plan

  variables {
    enable_monitor_ingress = false
    enable_rds             = true
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.grafana_unhealthy) == 0
    error_message = "enable_monitor_ingress = false이면 tg-grafana 경보를 꺼야 합니다."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.monitoring_status_check.treat_missing_data == "breaching"
    error_message = "Grafana 외부 공개를 꺼도 모니터링 EC2 자체 상태 검사 경보는 유지해야 합니다."
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.rds_free_storage_low) == 1 &&
      length(aws_cloudwatch_metric_alarm.rds_cpu_credit_low) == 1 &&
      aws_cloudwatch_metric_alarm.rds_free_storage_low[0].dimensions["DBInstanceIdentifier"] == "korus-dev" &&
      aws_cloudwatch_metric_alarm.rds_cpu_credit_low[0].dimensions["DBInstanceIdentifier"] == "korus-dev"
    )
    error_message = "enable_rds = true이면 RDS 여유 공간과 CPU 크레딧 경보를 만들어야 합니다."
  }
}

run "demo_and_pinned_ami" {
  command = plan

  variables {
    environment          = "demo"
    ami_id               = "ami-0fedcba9876543210"
    app_min_size         = 2
    app_desired_capacity = 2
  }

  assert {
    condition = (
      length(data.aws_ssm_parameter.al2023_ami) == 0 &&
      aws_launch_template.app.image_id == "ami-0fedcba9876543210" &&
      aws_instance.monitoring.ami == "ami-0fedcba9876543210"
    )
    error_message = "ami_id를 지정하면 SSM 조회 없이 지정한 AMI로 고정해야 합니다."
  }

  assert {
    condition = (
      strcontains(data.aws_iam_policy_document.app.json, "/korus/demo/app/*") &&
      !strcontains(data.aws_iam_policy_document.app.json, "/korus/dev/") &&
      strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/demo/grafana_admin_password") &&
      !strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/dev/")
    )
    error_message = "demo 환경의 IAM 역할은 demo 경로만 허용하고 dev 경로를 포함하지 않아야 합니다."
  }
}

run "rejects_invalid_ami_id" {
  command = plan

  variables {
    ami_id = "al2023-latest"
  }

  expect_failures = [var.ami_id]
}

run "rejects_invalid_asg_capacity" {
  command = plan

  variables {
    app_min_size         = 2
    app_desired_capacity = 1
  }

  expect_failures = [var.app_desired_capacity]
}

run "rejects_invalid_compose_checksum" {
  command = plan

  variables {
    docker_compose_sha256 = "not-a-sha256"
  }

  expect_failures = [var.docker_compose_sha256]
}
