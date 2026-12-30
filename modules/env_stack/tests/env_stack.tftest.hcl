# AWS에 접속하지 않고 plan만 실행해 하위 모듈의 연결, 토글, 입력값 검증을 확인합니다.
# 리소스별 설정은 각 하위 모듈의 tests/에서 확인합니다.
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
  target = module.app.data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = module.monitoring.data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

override_data {
  target = data.aws_ssm_parameter.al2023_ami
  values = { value = "ami-0123456789abcdef0" }
}

override_resource {
  target          = module.monitoring.aws_instance.monitoring
  override_during = plan
  values = {
    id         = "i-00000000000000001"
    private_ip = "10.42.10.10"
  }
}

override_resource {
  target          = module.app.aws_launch_template.app
  override_during = plan
  values = {
    id             = "lt-00000000000000001"
    latest_version = 1
  }
}

run "default_wiring" {
  command = plan

  assert {
    condition     = module.nat.subnet_id == "subnet-0000000000000001a"
    error_message = "NAT Gateway는 기본 가용 영역의 퍼블릭 서브넷에 있어야 합니다."
  }

  assert {
    condition     = output.db_address == null && output.db_name == null && output.db_master_secret_arn == null && length(module.rds) == 0
    error_message = "enable_rds를 지정하지 않으면 RDS를 만들지 않고 출력값은 null이어야 합니다."
  }

  assert {
    condition     = output.api_url == "https://api.example.com" && output.monitor_url == "https://monitor.example.com"
    error_message = "출력한 접속 주소가 도메인과 다릅니다."
  }

  assert {
    condition     = output.app_asg_name == "korus-dev-app" && output.monitoring_instance_id == "i-00000000000000001" && output.monitoring_private_ip == "10.42.10.10"
    error_message = "서버 출력값이 app, monitoring 모듈과 연결되지 않았습니다."
  }

  assert {
    condition = output.alarm_names == [
      "korus-dev-app-no-healthy-targets",
      "korus-dev-app-unhealthy-targets",
      "korus-dev-app-target-5xx",
      "korus-dev-monitoring-status-check",
      "korus-dev-monitoring-cpu-credit-low",
      "korus-dev-grafana-unhealthy",
    ]
    error_message = "기본 상태의 경보 목록이 설계와 다릅니다."
  }
}

run "toggles_reach_modules" {
  command = plan

  variables {
    enable_monitor_ingress = false
    enable_rds             = true
  }

  assert {
    condition     = output.monitor_url == null && output.db_name == "korus"
    error_message = "enable_monitor_ingress와 enable_rds가 하위 모듈에 전달되지 않았습니다."
  }

  assert {
    condition = output.alarm_names == [
      "korus-dev-app-no-healthy-targets",
      "korus-dev-app-unhealthy-targets",
      "korus-dev-app-target-5xx",
      "korus-dev-monitoring-status-check",
      "korus-dev-monitoring-cpu-credit-low",
      "korus-dev-rds-free-storage-low",
      "korus-dev-rds-cpu-credit-low",
    ]
    error_message = "Grafana 공개를 끄면 tg-grafana 경보만 빠지고, RDS를 켜면 RDS 경보가 추가돼야 합니다."
  }
}

run "pinned_ami_skips_lookup" {
  command = plan

  variables {
    ami_id = "ami-0fedcba9876543210"
  }

  assert {
    condition     = length(data.aws_ssm_parameter.al2023_ami) == 0 && local.ami_id == "ami-0fedcba9876543210"
    error_message = "ami_id를 지정하면 SSM 조회 없이 지정한 AMI로 고정해야 합니다."
  }
}

run "worker_needs_ca_and_source" {
  command = plan

  variables {
    enable_worker_mtls = true
  }

  expect_failures = [var.enable_worker_mtls]
}

run "rejects_url_as_domain" {
  command = plan

  variables {
    domain_name = "https://example.com/"
  }

  expect_failures = [var.domain_name]
}

run "rejects_unknown_primary_zone" {
  command = plan

  variables {
    primary_availability_zone = "ap-southeast-2b"
  }

  expect_failures = [var.public_subnet_ids, var.app_subnet_ids]
}

run "rejects_unknown_environment" {
  command = plan

  variables {
    environment = "prod"
  }

  expect_failures = [var.environment]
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
