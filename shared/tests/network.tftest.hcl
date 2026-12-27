# AWS에 접속하지 않고 plan만 실행해 네트워크 경계를 확인합니다.
#   terraform init -backend=false && terraform test

provider "aws" {
  region                      = "ap-southeast-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

variables {
  domain_name = "example.com"
  alert_email = "alert@example.com"
}

run "subnets" {
  command = plan

  assert {
    condition = [
      aws_subnet.public["a"].cidr_block, aws_subnet.public["c"].cidr_block,
      aws_subnet.app["a"].cidr_block, aws_subnet.app["c"].cidr_block,
      aws_subnet.db["a"].cidr_block, aws_subnet.db["c"].cidr_block,
      ] == [
      "10.42.0.0/24", "10.42.1.0/24",
      "10.42.10.0/24", "10.42.11.0/24",
      "10.42.20.0/24", "10.42.21.0/24",
    ]
    error_message = "서브넷 주소가 설계와 다릅니다."
  }

  assert {
    condition     = aws_subnet.app["a"].availability_zone == "ap-southeast-2a" && aws_subnet.app["c"].availability_zone == "ap-southeast-2c"
    error_message = "서브넷이 서로 다른 가용 영역 2개에 있어야 합니다."
  }

  assert {
    condition     = alltrue([for s in concat(values(aws_subnet.public), values(aws_subnet.app), values(aws_subnet.db)) : !s.map_public_ip_on_launch])
    error_message = "공인 IP를 자동으로 할당하는 서브넷이 있습니다."
  }
}

run "security_groups" {
  command = plan

  assert {
    condition     = [for k, r in aws_vpc_security_group_ingress_rule.main : "${k}:${r.from_port}" if r.cidr_ipv4 != null] == ["alb_from_internet:443"]
    error_message = "인터넷에서 들어오는 규칙은 ALB의 443 하나여야 합니다."
  }

  assert {
    condition     = alltrue([for r in values(aws_vpc_security_group_ingress_rule.main) : r.from_port == r.to_port && contains([443, 8000, 3000, 3100, 5432], r.from_port)])
    error_message = "SSH(22), Prometheus(9090) 등 허용하지 않은 포트가 열려 있습니다."
  }

  assert {
    condition = (
      [for r in values(local.ingress_rules) : "${r.peer}->${r.group}" if r.port == 3100] == ["app->monitor"] &&
      [for r in values(local.egress_rules) : "${r.group}->${r.peer}" if r.port == 3100] == ["app->monitor"]
    )
    error_message = "Loki(3100)는 앱 서버(sg-app)에서 모니터링 서버(sg-monitor)로만 허용해야 합니다."
  }

  assert {
    condition     = alltrue([for r in values(aws_vpc_security_group_egress_rule.main) : r.ip_protocol == "tcp" && (r.cidr_ipv4 == null || r.from_port == 443)])
    error_message = "인터넷으로 나가는 규칙은 HTTPS 443만 허용합니다."
  }

  assert {
    condition     = length([for r in values(local.egress_rules) : r if r.group == "db"]) == 0 && [for r in values(local.ingress_rules) : r.peer if r.group == "db"] == ["app"]
    error_message = "DB는 앱에서 들어오는 연결만 받고 송신 규칙이 없어야 합니다."
  }
}

run "s3_endpoint_policy" {
  command = plan

  assert {
    condition = toset(flatten([for s in jsondecode(aws_vpc_endpoint.s3.policy).Statement : s.Resource])) == toset([
      "arn:aws:s3:::korus-deploy-123456789012-ap-southeast-2",
      "arn:aws:s3:::korus-deploy-123456789012-ap-southeast-2/*",
      "arn:aws:s3:::korus-docs-123456789012-ap-southeast-2",
      "arn:aws:s3:::korus-docs-123456789012-ap-southeast-2/*",
      "arn:aws:s3:::prod-ap-southeast-2-starport-layer-bucket/*",
      "arn:aws:s3:::al2023-repos-ap-southeast-2-de612dc2/*",
    ])
    error_message = "S3 엔드포인트가 허용하는 버킷이 설계와 다릅니다."
  }
}
