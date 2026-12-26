# 환경별 설정값, 로그 그룹, 경보 토픽입니다. dev/를 매일 지워도 값과 기록이 남습니다.

locals {
  environments = toset(["dev", "demo"])

  # 앱 서버와 모니터링 서버의 권한을 나눌 수 있도록 로그 그룹도 역할별로 만듭니다.
  log_groups = {
    for pair in setproduct(local.environments, ["app", "monitoring"]) :
    "${pair[0]}/${pair[1]}" => "/${var.project}/${pair[0]}/${pair[1]}"
  }
}

# ------------------------------------------------------------------------------
# 1. Parameter Store — 비밀값은 여기에 추가하지 않습니다.
#    Terraform으로 만들면 값이 State에 남으므로 CLI로 넣습니다(README.md 참고).
# ------------------------------------------------------------------------------
resource "aws_ssm_parameter" "backend_image_digest" {
  for_each = local.environments

  name        = "/${var.project}/${each.key}/backend_image_digest"
  description = "Backend image digest to run (updated by the backend deploy workflow)"
  type        = "String"
  value       = "not-deployed"

  # 첫 배포부터는 배포 워크플로가 sha256:... 값으로 바꾸므로 Terraform이 되돌리지 않게 합니다.
  lifecycle {
    ignore_changes = [value]
  }
}

# ------------------------------------------------------------------------------
# 2. CloudWatch 로그 그룹 — 14일 보관
# ------------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "main" {
  for_each = local.log_groups

  name              = each.value
  retention_in_days = 14
}

# ------------------------------------------------------------------------------
# 3. 경보 토픽 — CloudWatch 경보를 이메일로 보냅니다. 경보는 dev/·demo/에서 만듭니다.
# ------------------------------------------------------------------------------

# 암호화하지 않습니다. AWS 관리형 키(alias/aws/sns)를 쓰면 CloudWatch가 경보를 보내지 못하고,
# 고객 관리 KMS 키는 비용이 듭니다. 경보에는 리소스 이름과 지표만 담기고 비밀값은 없습니다.
# https://repost.aws/knowledge-center/cloudwatch-configure-alarm-sns
#trivy:ignore:AWS-0095
resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"
}

# 받은 메일의 확인 링크를 눌러야 경보가 전달됩니다.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}
