output "api_url" {
  description = "백엔드 API 주소"
  value       = "https://${local.api_host}"
}

output "monitor_url" {
  description = "Grafana 주소. enable_monitor_ingress = false이면 null입니다."
  value       = var.enable_monitor_ingress ? "https://${local.monitor_host}" : null
}

output "arn_suffix" {
  description = "경보 지표에 쓸 ALB ARN 접미사"
  value       = aws_lb.main.arn_suffix
}

output "app_target_group_arn" {
  description = "tg-app ARN"
  value       = aws_lb_target_group.app.arn
}

output "app_target_group_arn_suffix" {
  description = "경보 지표에 쓸 tg-app ARN 접미사"
  value       = aws_lb_target_group.app.arn_suffix
}

output "grafana_target_group_arn" {
  description = "tg-grafana ARN"
  value       = aws_lb_target_group.grafana.arn
}

output "grafana_target_group_arn_suffix" {
  description = "경보 지표에 쓸 tg-grafana ARN 접미사"
  value       = aws_lb_target_group.grafana.arn_suffix
}
