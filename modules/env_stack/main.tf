# dev와 demo가 함께 쓰는 환경 모듈입니다. 리소스는 하위 모듈에 있고 여기서는 서로 연결만 합니다.
# 하위 모듈에 module 단위 depends_on을 걸면 plan에서 IAM 정책이 미정으로 바뀌므로, 순서는 nat_route_ids로 정합니다.

# ami_id를 지정하지 않으면 현재 리전의 최신 Amazon Linux 2023 x86_64 AMI를 조회합니다.
data "aws_ssm_parameter" "al2023_ami" {
  count = var.ami_id == null ? 1 : 0

  name            = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
  with_decryption = false
}

locals {
  name_prefix = "${var.project}-${var.environment}"

  # 예: ap-southeast-2a → a. shared의 서브넷 맵이 이 접미사를 키로 씁니다.
  primary_az_suffix = substr(var.primary_availability_zone, -1, 1)

  ami_id = var.ami_id != null ? var.ami_id : nonsensitive(data.aws_ssm_parameter.al2023_ami[0].value)
}

module "nat" {
  source = "./nat"

  name_prefix     = local.name_prefix
  subnet_id       = var.public_subnet_ids[local.primary_az_suffix]
  route_table_ids = var.app_route_table_ids
}

module "alb" {
  source = "./alb"

  name_prefix         = local.name_prefix
  vpc_id              = var.vpc_id
  public_subnet_ids   = var.public_subnet_ids
  security_group_id   = var.alb_security_group_id
  domain_name         = var.domain_name
  route53_zone_id     = var.route53_zone_id
  acm_certificate_arn = var.acm_certificate_arn

  enable_monitor_ingress  = var.enable_monitor_ingress
  enable_worker_mtls      = var.enable_worker_mtls
  worker_ca_bundle_bucket = var.worker_ca_bundle_bucket
  worker_ca_bundle_key    = var.worker_ca_bundle_key
  worker_ingress_cidrs    = var.worker_ingress_cidrs
}

module "rds" {
  source = "./rds"
  count  = var.enable_rds ? 1 : 0

  name_prefix       = local.name_prefix
  environment       = var.environment
  subnet_ids        = var.db_subnet_ids
  security_group_id = var.db_security_group_id
  availability_zone = var.primary_availability_zone
  alerts_topic_arn  = var.alerts_topic_arn
}

module "monitoring" {
  source = "./monitoring"

  name_prefix   = local.name_prefix
  project       = var.project
  environment   = var.environment
  ami_id        = local.ami_id
  instance_type = var.monitoring_instance_type

  subnet_id         = var.app_subnet_ids[local.primary_az_suffix]
  security_group_id = var.monitor_security_group_id

  target_group_arn        = module.alb.grafana_target_group_arn
  target_group_arn_suffix = module.alb.grafana_target_group_arn_suffix
  alb_arn_suffix          = module.alb.arn_suffix

  enable_monitor_ingress = var.enable_monitor_ingress
  domain_name            = var.domain_name
  deploy_bucket_name     = var.deploy_bucket_name
  log_group_name         = var.log_group_names["${var.environment}/monitoring"]
  docker_compose_version = var.docker_compose_version
  docker_compose_sha256  = var.docker_compose_sha256
  alerts_topic_arn       = var.alerts_topic_arn

  nat_route_ids = module.nat.route_ids
}

module "app" {
  source = "./app"

  name_prefix   = local.name_prefix
  project       = var.project
  environment   = var.environment
  ami_id        = local.ami_id
  instance_type = var.app_instance_type

  subnet_ids        = var.app_subnet_ids
  security_group_id = var.app_security_group_id
  min_size          = var.app_min_size
  desired_capacity  = var.app_desired_capacity
  max_size          = var.app_max_size

  scaling_metric       = var.app_scaling_metric
  scaling_target_value = var.app_scaling_target_value

  target_group_arn        = module.alb.app_target_group_arn
  target_group_arn_suffix = module.alb.app_target_group_arn_suffix
  alb_arn_suffix          = module.alb.arn_suffix

  docs_bucket_name       = var.docs_bucket_name
  backend_repository_url = var.backend_repository_url
  loki_url               = "http://${module.monitoring.private_ip}:3100"
  domain_name            = var.domain_name
  deploy_bucket_name     = var.deploy_bucket_name
  log_group_name         = var.log_group_names["${var.environment}/app"]
  docker_compose_version = var.docker_compose_version
  docker_compose_sha256  = var.docker_compose_sha256
  alerts_topic_arn       = var.alerts_topic_arn

  nat_route_ids = module.nat.route_ids
}
