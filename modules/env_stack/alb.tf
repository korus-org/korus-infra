# 인터넷에서 들어오는 유일한 입구입니다. HTTPS는 ALB에서 끝내고 앱과 Grafana에는 HTTP로 전달합니다.
# 443 리스너 하나를 호스트 이름으로 나눠 쓰므로 ALB를 더 만들지 않습니다.

locals {
  api_host     = "api.${var.domain_name}"
  monitor_host = "monitor.${var.domain_name}"
  worker_host  = "worker.${var.domain_name}"

  # /metrics만 막으면 인코딩한 주소로 우회할 여지가 있어, api는 여기 적은 경로만 앱으로 보냅니다.
  # 규칙 하나에는 호스트와 경로를 합쳐 5개까지만 넣을 수 있습니다.
  api_paths = ["/health", "/health/db", "/api/*"]

  # 443의 /api/*와 겹치지 않게 두어, 인증서 없이는 워커용 주소에 닿지 못하게 합니다.
  worker_paths = ["/worker/*"]

  # TLS 1.2와 1.3만 받습니다. 지정하지 않으면 TLS 1.0까지 받는 예전 정책이 적용됩니다.
  ssl_policy = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"

  worker_count = var.enable_worker_mtls ? 1 : 0
}

# 사용자가 접속하는 공개 ALB라 인터넷에 열어 둡니다. 들어오는 포트는 보안 그룹이 제한합니다.
#trivy:ignore:AWS-0053
resource "aws_lb" "main" {
  name               = local.name_prefix
  load_balancer_type = "application"
  internal           = false
  security_groups    = [var.alb_security_group_id]
  subnets            = values(var.public_subnet_ids)

  # 기본값 60초로는 LLM 답변처럼 느린 응답이 504로 끊길 수 있습니다.
  idle_timeout = 120

  drop_invalid_header_fields = true
}

# ------------------------------------------------------------------------------
# 대상 그룹. 서버 등록은 INFRA-008에서 합니다.
# ------------------------------------------------------------------------------
resource "aws_lb_target_group" "app" {
  name        = "${local.name_prefix}-app"
  vpc_id      = var.vpc_id
  target_type = "instance"
  protocol    = "HTTP"
  port        = 8000

  # 서버를 뺄 때 처리 중인 요청이 끝나기를 기다리는 시간(초)입니다.
  deregistration_delay = 60

  # DB 장애로 앱 서버가 모두 교체되지 않게 앱 자체만 확인합니다. DB는 /health/db에서 봅니다.
  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group" "grafana" {
  name        = "${local.name_prefix}-grafana"
  vpc_id      = var.vpc_id
  target_type = "instance"
  protocol    = "HTTP"
  port        = 3000

  deregistration_delay = 30

  health_check {
    path                = "/api/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

# ------------------------------------------------------------------------------
# HTTPS 443: 사용자와 팀원
# ------------------------------------------------------------------------------
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  protocol          = "HTTPS"
  port              = 443
  ssl_policy        = local.ssl_policy
  certificate_arn   = var.acm_certificate_arn

  # 아래 규칙에 맞지 않는 호스트와 경로는 서버로 보내지 않습니다.
  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not Found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "block_metrics" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 10

  condition {
    path_pattern {
      values = ["/metrics", "/metrics/*"]
    }
  }

  action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "api" {
  listener_arn = aws_lb_listener.https.arn
  priority     = 20

  condition {
    host_header {
      values = [local.api_host]
    }
  }

  condition {
    path_pattern {
      values = local.api_paths
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# 끄면 규칙만 사라져 monitor 주소가 404를 돌려줍니다. 다시 켜면 DNS 변경을 기다리지 않고 바로 열립니다.
resource "aws_lb_listener_rule" "monitor" {
  count = var.enable_monitor_ingress ? 1 : 0

  listener_arn = aws_lb_listener.https.arn
  priority     = 30

  condition {
    host_header {
      values = [local.monitor_host]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.grafana.arn
  }
}

# ------------------------------------------------------------------------------
# mTLS 8443: 집 노트북 워커 (기본값 꺼짐)
# ------------------------------------------------------------------------------
resource "aws_lb_trust_store" "worker" {
  count = local.worker_count

  name                             = "${local.name_prefix}-worker"
  ca_certificates_bundle_s3_bucket = var.worker_ca_bundle_bucket
  ca_certificates_bundle_s3_key    = var.worker_ca_bundle_key
}

resource "aws_lb_listener" "worker" {
  count = local.worker_count

  load_balancer_arn = aws_lb.main.arn
  protocol          = "HTTPS"
  port              = 8443
  ssl_policy        = local.ssl_policy
  certificate_arn   = var.acm_certificate_arn

  # 신뢰 저장소의 CA가 발급한 인증서를 내지 않으면 연결 단계에서 거부합니다.
  mutual_authentication {
    mode            = "verify"
    trust_store_arn = aws_lb_trust_store.worker[0].arn
  }

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not Found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "worker" {
  count = local.worker_count

  listener_arn = aws_lb_listener.worker[0].arn
  priority     = 10

  condition {
    host_header {
      values = [local.worker_host]
    }
  }

  condition {
    path_pattern {
      values = local.worker_paths
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# 워커를 켠 동안에만 필요한 규칙이라 shared의 규칙 표가 아니라 환경과 함께 만들고 지웁니다.
resource "aws_vpc_security_group_ingress_rule" "worker" {
  for_each = var.enable_worker_mtls ? toset(var.worker_ingress_cidrs) : toset([])

  security_group_id = var.alb_security_group_id
  description       = "Laptop worker mTLS"
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 8443
  to_port           = 8443
}

# ------------------------------------------------------------------------------
# DNS. 같은 주소를 dev와 demo가 번갈아 쓰므로 한 번에 한 환경만 켭니다.
# ------------------------------------------------------------------------------
resource "aws_route53_record" "alb" {
  for_each = merge(
    { api = local.api_host, monitor = local.monitor_host },
    var.enable_worker_mtls ? { worker = local.worker_host } : {},
  )

  zone_id = var.route53_zone_id
  name    = each.value
  type    = "A"

  alias {
    name                   = aws_lb.main.dns_name
    zone_id                = aws_lb.main.zone_id
    evaluate_target_health = false
  }
}
