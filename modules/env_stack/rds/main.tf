# 비공개 PostgreSQL입니다. env_stack이 enable_rds = true일 때만 이 모듈을 부릅니다.
# pgvector는 앱의 마이그레이션에서 CREATE EXTENSION IF NOT EXISTS vector;로 켭니다.

locals {
  # demo는 데이터를 보호하고, dev는 매일 빠르게 지웁니다.
  protect_db = var.environment == "demo"
}

resource "aws_db_subnet_group" "main" {
  name       = var.name_prefix
  subnet_ids = values(var.subnet_ids)
}

resource "aws_db_parameter_group" "main" {
  name   = "${var.name_prefix}-postgres16"
  family = "postgres16"

  # TLS가 아닌 연결을 거부합니다.
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
}

resource "aws_db_instance" "main" {
  identifier     = var.name_prefix
  engine         = "postgres"
  engine_version = "16"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "korus"
  username = "korus_admin"

  # 암호는 RDS가 만들어 Secrets Manager에 보관하므로 Terraform State에 남지 않습니다.
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.main.name
  parameter_group_name   = aws_db_parameter_group.main.name
  vpc_security_group_ids = [var.security_group_id]
  availability_zone      = var.availability_zone
  multi_az               = false
  publicly_accessible    = false

  # 시연 중에 버전 업데이트로 재시작하지 않게 합니다.
  auto_minor_version_upgrade = false
  apply_immediately          = !local.protect_db

  # 백업은 03:00, 점검은 월요일 04:00(KST)에 실행합니다. 아래 시각은 UTC입니다.
  backup_window           = "18:00-18:30"
  maintenance_window      = "sun:19:00-sun:19:30"
  backup_retention_period = local.protect_db ? 7 : 0

  # demo를 지우려면 deletion_protection을 먼저 끄고 적용해야 합니다.
  deletion_protection       = local.protect_db
  skip_final_snapshot       = !local.protect_db
  final_snapshot_identifier = local.protect_db ? "${var.name_prefix}-final-${formatdate("YYYYMMDDhhmmss", plantimestamp())}" : null
  copy_tags_to_snapshot     = true

  lifecycle {
    # 스냅샷 이름은 만들 때 한 번만 정합니다. 무시하지 않으면 plan마다 변경으로 표시됩니다.
    ignore_changes = [final_snapshot_identifier]
  }
}
