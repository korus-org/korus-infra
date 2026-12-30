output "public_ip" {
  description = "NAT Gateway의 공인 IP"
  value       = aws_eip.nat.public_ip
}

output "route_ids" {
  description = "NAT 기본 경로 ID. 서버를 경로보다 나중에 만들 때 씁니다."
  value       = [for r in aws_route.app_to_internet : r.id]
}

output "subnet_id" {
  description = "NAT Gateway를 둔 퍼블릭 서브넷 ID"
  value       = aws_nat_gateway.main.subnet_id
}
