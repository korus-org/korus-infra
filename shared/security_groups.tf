# 보안 그룹은 직전 발신자의 보안 그룹만 참조합니다(인터넷 443 제외).
# AWS 제약: 이름은 "sg-"로 시작할 수 없고, 설명에는 한글을 쓸 수 없습니다.

locals {
  security_groups = {
    alb     = "Public ALB"
    app     = "FastAPI app servers"
    monitor = "Prometheus, Grafana, and Loki server"
    db      = "RDS PostgreSQL"
  }

  # group: 규칙을 붙일 보안 그룹, peer: 상대 보안 그룹, cidr: 상대가 인터넷일 때만 사용
  ingress_rules = {
    alb_from_internet = { group = "alb", port = 443, peer = null, cidr = "0.0.0.0/0" }
    app_from_alb      = { group = "app", port = 8000, peer = "alb", cidr = null }
    app_from_monitor  = { group = "app", port = 8000, peer = "monitor", cidr = null }
    monitor_from_alb  = { group = "monitor", port = 3000, peer = "alb", cidr = null }
    monitor_from_app  = { group = "monitor", port = 3100, peer = "app", cidr = null }
    db_from_app       = { group = "db", port = 5432, peer = "app", cidr = null }
  }

  # db에는 송신 규칙이 없습니다. 응답은 상태 추적으로 허용됩니다.
  egress_rules = {
    alb_to_app       = { group = "alb", port = 8000, peer = "app", cidr = null }
    alb_to_monitor   = { group = "alb", port = 3000, peer = "monitor", cidr = null }
    app_to_db        = { group = "app", port = 5432, peer = "db", cidr = null }
    app_to_monitor   = { group = "app", port = 3100, peer = "monitor", cidr = null }
    app_to_https     = { group = "app", port = 443, peer = null, cidr = "0.0.0.0/0" }
    monitor_to_app   = { group = "monitor", port = 8000, peer = "app", cidr = null }
    monitor_to_https = { group = "monitor", port = 443, peer = null, cidr = "0.0.0.0/0" }
  }
}

# 기본 보안 그룹의 규칙을 모두 지워, 보안 그룹을 지정하지 않은 리소스가 통신하지 못하게 합니다.
resource "aws_default_security_group" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-default-unused" }
}

# egress를 적지 않으면 Terraform이 AWS 기본 전체 송신 규칙을 제거합니다.
resource "aws_security_group" "main" {
  for_each = local.security_groups

  name        = "${var.project}-sg-${each.key}"
  description = each.value
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.project}-sg-${each.key}" }
}

resource "aws_vpc_security_group_ingress_rule" "main" {
  for_each = local.ingress_rules

  security_group_id            = aws_security_group.main[each.value.group].id
  description                  = replace(each.key, "_", " ")
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.peer == null ? null : aws_security_group.main[each.value.peer].id
}

resource "aws_vpc_security_group_egress_rule" "main" {
  for_each = local.egress_rules

  security_group_id            = aws_security_group.main[each.value.group].id
  description                  = replace(each.key, "_", " ")
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  cidr_ipv4                    = each.value.cidr
  referenced_security_group_id = each.value.peer == null ? null : aws_security_group.main[each.value.peer].id
}
