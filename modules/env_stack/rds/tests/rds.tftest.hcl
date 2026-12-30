# AWS에 접속하지 않고 plan만 실행해 비공개 설정과 환경별 보호 설정을 확인합니다.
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
  name_prefix       = "korus-dev"
  environment       = "dev"
  subnet_ids        = { a = "subnet-0000000000000000a", c = "subnet-0000000000000000c" }
  security_group_id = "sg-0000000000000000d"
  availability_zone = "ap-southeast-2a"
  alerts_topic_arn  = "arn:aws:sns:ap-southeast-2:123456789012:korus-alerts"
}

run "dev_is_private_and_disposable" {
  command = plan

  assert {
    condition     = !aws_db_instance.main.publicly_accessible && aws_db_instance.main.storage_encrypted
    error_message = "RDS는 공인 접속을 막고 저장소를 암호화해야 합니다."
  }

  assert {
    condition     = aws_db_instance.main.vpc_security_group_ids == toset(["sg-0000000000000000d"])
    error_message = "RDS에는 DB 전용 보안 그룹만 붙여야 합니다."
  }

  assert {
    condition     = aws_db_instance.main.manage_master_user_password && aws_db_instance.main.password == null
    error_message = "마스터 암호는 Secrets Manager가 관리해야 합니다."
  }

  assert {
    condition     = [for p in aws_db_parameter_group.main.parameter : p.value if p.name == "rds.force_ssl"] == ["1"]
    error_message = "TLS가 아닌 DB 연결을 거부해야 합니다."
  }

  assert {
    condition     = aws_db_instance.main.instance_class == "db.t4g.micro" && aws_db_instance.main.allocated_storage == 20 && !aws_db_instance.main.multi_az
    error_message = "비용 산정 기준(db.t4g.micro, 20GB, Single-AZ)과 다릅니다."
  }

  assert {
    condition     = !aws_db_instance.main.deletion_protection && aws_db_instance.main.skip_final_snapshot && aws_db_instance.main.backup_retention_period == 0
    error_message = "dev DB는 매일 지울 수 있어야 합니다."
  }
}

run "alarms_watch_this_db" {
  command = plan

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.rds_free_storage_low.dimensions["DBInstanceIdentifier"] == "korus-dev" &&
      aws_cloudwatch_metric_alarm.rds_cpu_credit_low.dimensions["DBInstanceIdentifier"] == "korus-dev"
    )
    error_message = "RDS 여유 공간과 CPU 크레딧 경보는 이 DB를 감시해야 합니다."
  }
}

run "demo_is_protected" {
  command = plan

  variables {
    name_prefix = "korus-demo"
    environment = "demo"
  }

  assert {
    condition     = aws_db_instance.main.deletion_protection && !aws_db_instance.main.skip_final_snapshot && aws_db_instance.main.backup_retention_period == 7
    error_message = "demo DB는 삭제 보호, 최종 스냅샷, 7일 백업을 켜야 합니다."
  }

  assert {
    condition     = startswith(aws_db_instance.main.final_snapshot_identifier, "korus-demo-final-")
    error_message = "demo DB의 최종 스냅샷 이름이 없습니다."
  }
}
