# demo 환경입니다. 공용 자원은 shared state에서 읽고 여기서는 만들지 않습니다.

data "terraform_remote_state" "shared" {
  backend = "s3"

  config = {
    bucket = var.tfstate_bucket_name
    key    = "shared/terraform.tfstate"
    region = var.aws_region
  }
}

locals {
  shared = data.terraform_remote_state.shared.outputs
}

module "env_stack" {
  source = "../modules/env_stack"

  environment  = "demo"
  enable_rds   = var.enable_rds
  app_min_size = var.app_min_size
  # 최소 대수를 올려 만들 때 희망 대수가 그보다 작으면 검증에 걸립니다.
  app_desired_capacity = var.app_min_size
  ami_id               = var.ami_id

  vpc_id                    = local.shared.vpc_id
  public_subnet_ids         = local.shared.public_subnet_ids
  app_subnet_ids            = local.shared.app_subnet_ids
  app_route_table_ids       = local.shared.app_route_table_ids
  db_subnet_ids             = local.shared.db_subnet_ids
  primary_availability_zone = "${var.aws_region}${local.shared.primary_az_suffix}"

  alb_security_group_id     = local.shared.security_group_ids["alb"]
  app_security_group_id     = local.shared.security_group_ids["app"]
  monitor_security_group_id = local.shared.security_group_ids["monitor"]
  db_security_group_id      = local.shared.security_group_ids["db"]

  domain_name         = local.shared.domain_name
  route53_zone_id     = local.shared.route53_zone_id
  acm_certificate_arn = local.shared.acm_certificate_arn

  deploy_bucket_name     = local.shared.deploy_bucket_name
  docs_bucket_name       = local.shared.docs_bucket_name
  backend_repository_url = local.shared.backend_repository_url
  log_group_names        = local.shared.log_group_names
  alerts_topic_arn       = local.shared.alerts_topic_arn
}
