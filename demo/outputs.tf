output "api_url" {
  description = "백엔드 API 주소"
  value       = module.env_stack.api_url
}

output "monitor_url" {
  description = "Grafana 주소"
  value       = module.env_stack.monitor_url
}

output "app_asg_name" {
  description = "앱 Auto Scaling Group 이름"
  value       = module.env_stack.app_asg_name
}
