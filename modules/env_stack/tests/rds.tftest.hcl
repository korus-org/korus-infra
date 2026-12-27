# AWS에 접속하지 않고 plan만 실행합니다.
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

  # 아래는 RDS와 관계없지만 모듈의 필수 변수라서 넣습니다.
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

run "rds_is_off_by_default" {
  command = plan

  assert {
    condition     = length(aws_db_instance.main) + length(aws_db_subnet_group.main) + length(aws_db_parameter_group.main) == 0
    error_message = "enable_rds를 지정하지 않으면 RDS 리소스를 만들지 않아야 합니다."
  }

  assert {
    condition     = output.db_address == null && output.db_master_secret_arn == null
    error_message = "RDS가 꺼져 있으면 출력값은 null이어야 합니다."
  }
}

run "dev_is_private_and_disposable" {
  command = plan

  variables {
    enable_rds = true
  }

  assert {
    condition     = !aws_db_instance.main[0].publicly_accessible && aws_db_instance.main[0].storage_encrypted
    error_message = "RDS는 공인 접속을 막고 저장소를 암호화해야 합니다."
  }

  assert {
    condition     = aws_db_instance.main[0].vpc_security_group_ids == toset(["sg-0000000000000000d"])
    error_message = "RDS에는 DB 전용 보안 그룹만 붙여야 합니다."
  }

  assert {
    condition     = aws_db_instance.main[0].manage_master_user_password && aws_db_instance.main[0].password == null
    error_message = "마스터 암호는 Secrets Manager가 관리해야 합니다."
  }

  assert {
    condition     = [for p in aws_db_parameter_group.main[0].parameter : p.value if p.name == "rds.force_ssl"] == ["1"]
    error_message = "TLS가 아닌 DB 연결을 거부해야 합니다."
  }

  assert {
    condition     = aws_db_instance.main[0].instance_class == "db.t4g.micro" && aws_db_instance.main[0].allocated_storage == 20 && !aws_db_instance.main[0].multi_az
    error_message = "비용 산정 기준(db.t4g.micro, 20GB, Single-AZ)과 다릅니다."
  }

  assert {
    condition     = !aws_db_instance.main[0].deletion_protection && aws_db_instance.main[0].skip_final_snapshot && aws_db_instance.main[0].backup_retention_period == 0
    error_message = "dev DB는 매일 지울 수 있어야 합니다."
  }
}

run "demo_is_protected" {
  command = plan

  variables {
    environment = "demo"
    enable_rds  = true
  }

  assert {
    condition     = aws_db_instance.main[0].deletion_protection && !aws_db_instance.main[0].skip_final_snapshot && aws_db_instance.main[0].backup_retention_period == 7
    error_message = "demo DB는 삭제 보호, 최종 스냅샷, 7일 백업을 켜야 합니다."
  }

  assert {
    condition     = startswith(aws_db_instance.main[0].final_snapshot_identifier, "korus-demo-final-")
    error_message = "demo DB의 최종 스냅샷 이름이 없습니다."
  }
}

run "rejects_unknown_environment" {
  command = plan

  variables {
    environment = "prod"
  }

  expect_failures = [var.environment]
}
