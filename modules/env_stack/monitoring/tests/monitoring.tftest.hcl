# AWS에 접속하지 않고 plan만 실행해 모니터링 EC2·IAM·부팅 스크립트·경보를 확인합니다.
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
  instance_type = "t3.small"

  subnet_id              = "subnet-0000000000000002a"
  security_group_id      = "sg-0000000000000000c"
  enable_monitor_ingress = true

  target_group_arn        = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:targetgroup/grafana/1111111111111111"
  target_group_arn_suffix = "targetgroup/korus-dev-grafana/1111111111111111"
  alb_arn_suffix          = "app/korus-dev/1111111111111111"

  domain_name            = "example.com"
  deploy_bucket_name     = "korus-deploy-123456789012-ap-southeast-2"
  log_group_name         = "/korus/dev/monitoring"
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
  target          = aws_instance.monitoring
  override_during = plan
  values = {
    id         = "i-00000000000000001"
    private_ip = "10.42.10.10"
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
      aws_lb_target_group_attachment.grafana.target_group_arn == var.target_group_arn &&
      aws_lb_target_group_attachment.grafana.target_id == aws_instance.monitoring.id &&
      aws_lb_target_group_attachment.grafana.port == 3000
    )
    error_message = "모니터링 서버는 tg-grafana(3000)에 등록해야 합니다."
  }
}

run "iam_least_privilege" {
  command = plan

  assert {
    condition     = aws_iam_role_policy_attachment.monitoring_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    error_message = "Session Manager와 Run Command를 위한 AmazonSSMManagedInstanceCore가 필요합니다."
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

run "user_data_script" {
  command = plan

  # EC2 사용자 데이터 한도(16KB)를 넘지 않도록 gzip 압축 크기를 검증합니다.
  assert {
    condition     = length(aws_instance.monitoring.user_data_base64) < 16384
    error_message = "압축한 사용자 데이터가 EC2 16KB 제한을 초과했습니다."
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

run "alarms" {
  command = plan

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
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].dimensions["TargetGroup"] == var.target_group_arn_suffix &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].alarm_actions == toset([var.alerts_topic_arn]) &&
      aws_cloudwatch_metric_alarm.grafana_unhealthy[0].ok_actions == toset([var.alerts_topic_arn])
    )
    error_message = "tg-grafana 비정상 경보는 지표 누락 시에도 SNS로 알려야 합니다."
  }
}

run "closing_ingress_keeps_instance_alarm" {
  command = plan

  variables {
    enable_monitor_ingress = false
  }

  assert {
    condition     = length(aws_cloudwatch_metric_alarm.grafana_unhealthy) == 0
    error_message = "enable_monitor_ingress = false이면 tg-grafana 경보를 꺼야 합니다."
  }

  assert {
    condition     = aws_cloudwatch_metric_alarm.monitoring_status_check.treat_missing_data == "breaching"
    error_message = "Grafana 외부 공개를 꺼도 모니터링 EC2 자체 상태 검사 경보는 유지해야 합니다."
  }
}

run "demo_iam_uses_demo_paths" {
  command = plan

  variables {
    name_prefix    = "korus-demo"
    environment    = "demo"
    log_group_name = "/korus/demo/monitoring"
  }

  assert {
    condition     = strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/demo/grafana_admin_password") && !strcontains(data.aws_iam_policy_document.monitoring.json, "/korus/dev/")
    error_message = "demo 환경의 IAM 역할은 demo 경로만 허용하고 dev 경로를 포함하지 않아야 합니다."
  }
}
