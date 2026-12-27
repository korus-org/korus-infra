# AWS에 접속하지 않고 plan만 실행해 외부 공개 경로를 확인합니다.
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

# AWS가 만든 뒤에야 정해지는 값을 미리 채워, 규칙이 어느 대상과 연결되는지 plan에서 비교합니다.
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

override_resource {
  target          = aws_lb_listener.https
  override_during = plan
  values          = { arn = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:listener/app/korus-dev/3333333333333333/4444444444444444" }
}

override_resource {
  target          = aws_lb_listener.worker
  override_during = plan
  values          = { arn = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:listener/app/korus-dev/3333333333333333/5555555555555555" }
}

override_resource {
  target          = aws_lb_trust_store.worker
  override_during = plan
  values          = { arn = "arn:aws:elasticloadbalancing:ap-southeast-2:123456789012:truststore/worker/6666666666666666" }
}

override_resource {
  target          = aws_nat_gateway.main
  override_during = plan
  values          = { id = "nat-00000000000000000" }
}

run "nat_routes" {
  command = plan

  assert {
    condition     = aws_nat_gateway.main.subnet_id == "subnet-0000000000000001a"
    error_message = "NAT Gateway는 기본 가용 영역의 퍼블릭 서브넷에 있어야 합니다."
  }

  assert {
    condition = {
      for k, r in aws_route.app_to_internet : k => [r.route_table_id, r.destination_cidr_block, r.nat_gateway_id]
      } == {
      a = ["rtb-0000000000000000a", "0.0.0.0/0", "nat-00000000000000000"]
      c = ["rtb-0000000000000000c", "0.0.0.0/0", "nat-00000000000000000"]
    }
    error_message = "앱 라우팅 테이블 2개의 기본 경로가 모두 NAT Gateway를 향해야 합니다."
  }
}

run "alb_and_target_groups" {
  command = plan

  assert {
    condition     = !aws_lb.main.internal && toset(aws_lb.main.security_groups) == toset(["sg-0000000000000000a"]) && length(aws_lb.main.subnets) == 2
    error_message = "ALB는 전용 보안 그룹만 붙여 두 퍼블릭 서브넷에 있어야 합니다."
  }

  assert {
    condition     = aws_lb_listener.https.protocol == "HTTPS" && aws_lb_listener.https.port == 443 && startswith(aws_lb_listener.https.ssl_policy, "ELBSecurityPolicy-TLS13-1-2-")
    error_message = "사용자용 리스너는 TLS 1.2 이상의 HTTPS 443이어야 합니다."
  }

  assert {
    condition = [
      for tg in [aws_lb_target_group.app, aws_lb_target_group.grafana] :
      "${tg.protocol}:${tg.port}${tg.health_check[0].path}:${tg.target_type}"
    ] == ["HTTP:8000/health:instance", "HTTP:3000/api/health:instance"]
    error_message = "대상 그룹의 포트나 상태 검사 주소가 앱(8000 /health), Grafana(3000 /api/health)와 다릅니다."
  }
}

run "public_routing" {
  command = plan

  assert {
    condition     = aws_lb_listener.https.default_action[0].type == "fixed-response" && aws_lb_listener.https.default_action[0].fixed_response[0].status_code == "404"
    error_message = "등록하지 않은 호스트와 경로는 404여야 합니다."
  }

  # 호스트 조건이 없어야 api와 monitor 모두에 적용되고, 가장 먼저 평가돼야 합니다.
  assert {
    condition = (
      aws_lb_listener_rule.block_metrics.action[0].fixed_response[0].status_code == "403" &&
      toset(flatten([for c in aws_lb_listener_rule.block_metrics.condition : [for p in c.path_pattern : p.values]])) == toset(["/metrics", "/metrics/*"]) &&
      length(flatten([for c in aws_lb_listener_rule.block_metrics.condition : c.host_header])) == 0 &&
      aws_lb_listener_rule.block_metrics.priority < min(aws_lb_listener_rule.api.priority, aws_lb_listener_rule.monitor[0].priority)
    )
    error_message = "/metrics는 모든 호스트에서 다른 규칙보다 먼저 403으로 막아야 합니다."
  }

  assert {
    condition = (
      aws_lb_listener_rule.api.action[0].target_group_arn == aws_lb_target_group.app.arn &&
      flatten([for c in aws_lb_listener_rule.api.condition : [for h in c.host_header : tolist(h.values)]]) == ["api.example.com"] &&
      toset(flatten([for c in aws_lb_listener_rule.api.condition : [for p in c.path_pattern : p.values]])) == toset(["/health", "/health/db", "/api/*"])
    )
    error_message = "api 호스트는 허용한 경로만 앱으로 보내야 합니다."
  }

  assert {
    condition = (
      aws_lb_listener_rule.monitor[0].action[0].target_group_arn == aws_lb_target_group.grafana.arn &&
      flatten([for c in aws_lb_listener_rule.monitor[0].condition : [for h in c.host_header : tolist(h.values)]]) == ["monitor.example.com"]
    )
    error_message = "monitor 호스트만 Grafana로 보내야 합니다."
  }

  assert {
    condition     = { for k, r in aws_route53_record.alb : k => "${r.type}:${r.name}" } == { api = "A:api.example.com", monitor = "A:monitor.example.com" }
    error_message = "기본 상태에서는 api와 monitor 주소만 만들어야 합니다."
  }

  assert {
    condition     = output.api_url == "https://api.example.com" && output.monitor_url == "https://monitor.example.com"
    error_message = "출력한 접속 주소가 도메인과 다릅니다."
  }
}

run "monitor_can_be_closed" {
  command = plan

  variables {
    enable_monitor_ingress = false
  }

  assert {
    condition     = length(aws_lb_listener_rule.monitor) == 0 && output.monitor_url == null
    error_message = "enable_monitor_ingress = false이면 Grafana로 가는 규칙이 없어야 합니다."
  }
}

run "worker_is_off_by_default" {
  command = plan

  assert {
    condition = (
      length(aws_lb_trust_store.worker) + length(aws_lb_listener.worker) + length(aws_lb_listener_rule.worker) +
      length(aws_vpc_security_group_ingress_rule.worker) == 0
    )
    error_message = "enable_worker_mtls를 지정하지 않으면 8443 관련 리소스를 만들지 않아야 합니다."
  }
}

run "worker_requires_client_certificate" {
  command = plan

  variables {
    enable_worker_mtls      = true
    worker_ca_bundle_bucket = "korus-deploy-123456789012-ap-southeast-2"
    worker_ca_bundle_key    = "worker/ca.pem"
    worker_ingress_cidrs    = ["203.0.113.10/32"]
  }

  assert {
    condition = (
      aws_lb_listener.worker[0].port == 8443 &&
      aws_lb_listener.worker[0].mutual_authentication[0].mode == "verify" &&
      aws_lb_listener.worker[0].mutual_authentication[0].trust_store_arn == aws_lb_trust_store.worker[0].arn &&
      aws_lb_listener.worker[0].default_action[0].fixed_response[0].status_code == "404"
    )
    error_message = "8443은 신뢰 저장소로 클라이언트 인증서를 확인하고, 나머지 요청은 404여야 합니다."
  }

  assert {
    condition = (
      aws_lb_listener_rule.worker[0].listener_arn == aws_lb_listener.worker[0].arn &&
      flatten([for c in aws_lb_listener_rule.worker[0].condition : [for h in c.host_header : tolist(h.values)]]) == ["worker.example.com"] &&
      flatten([for c in aws_lb_listener_rule.worker[0].condition : [for p in c.path_pattern : tolist(p.values)]]) == ["/worker/*"]
    )
    error_message = "워커 규칙은 8443 리스너에서 worker 호스트와 전용 경로만 받아야 합니다."
  }

  assert {
    condition     = [for r in aws_vpc_security_group_ingress_rule.worker : "${r.cidr_ipv4}:${r.from_port}-${r.to_port}"] == ["203.0.113.10/32:8443-8443"]
    error_message = "8443은 지정한 워커 주소에만 열어야 합니다."
  }

  # 443의 api 규칙이 워커 경로까지 받으면 인증서 없이 호출할 수 있습니다.
  assert {
    condition     = !anytrue([for p in local.api_paths : startswith(p, "/worker") || p == "/*" || p == "*"])
    error_message = "사용자용 443에서 워커 경로를 받으면 안 됩니다."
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
