# app · api · monitor 도메인이 함께 쓰는 DNS 영역과 인증서입니다.
# api · monitor 레코드는 ALB를 만드는 dev/·demo/에서, app 레코드는 Vercel 연동(INFRA-012)에서 추가합니다.

resource "aws_route53_zone" "main" {
  name    = var.domain_name
  comment = "${var.project} public zone"
}

# 와일드카드는 한 단계 아래 이름만 포함합니다. api.<도메인>은 되지만 a.api.<도메인>은 안 됩니다.
resource "aws_acm_certificate" "main" {
  domain_name               = var.domain_name
  subject_alternative_names = ["*.${var.domain_name}"]
  validation_method         = "DNS"

  # ALB가 쓰는 인증서는 삭제할 수 없으므로, 바꿀 때는 새 인증서를 먼저 만듭니다.
  lifecycle {
    create_before_destroy = true
  }
}

# <도메인>과 *.<도메인>은 검증 레코드가 같아서 하나만 만듭니다.
# 인증서 자동 갱신에도 쓰이므로 발급된 뒤에도 지우지 않습니다.
resource "aws_route53_record" "acm_validation" {
  for_each = {
    for option in aws_acm_certificate.main.domain_validation_options : option.domain_name => option
    if !startswith(option.domain_name, "*.")
  }

  zone_id = aws_route53_zone.main.zone_id
  name    = each.value.resource_record_name
  type    = each.value.resource_record_type
  records = [each.value.resource_record_value]
  ttl     = 300
}

# 인증서가 ISSUED가 될 때까지 기다립니다. 도메인의 네임서버를 먼저 바꾸지 않으면 여기서 멈춥니다.
resource "aws_acm_certificate_validation" "main" {
  certificate_arn         = aws_acm_certificate.main.arn
  validation_record_fqdns = [for record in aws_route53_record.acm_validation : record.fqdn]
}
