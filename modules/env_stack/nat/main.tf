# 앱 서브넷에서 인터넷으로 나가는 경로입니다. 비용을 줄이려고 NAT Gateway 1개를 두 가용 영역이 함께 씁니다.
# 켜 둔 시간만큼 요금이 나가므로 환경을 지울 때 EIP와 경로까지 함께 삭제합니다.

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = { Name = "${var.name_prefix}-nat" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = var.subnet_id

  tags = { Name = "${var.name_prefix}-nat" }
}

# 라우팅 테이블은 shared에 있고 기본 경로만 여기서 추가합니다.
# 다른 환경이 이미 켜져 있으면 같은 경로가 있어 생성이 실패합니다.
resource "aws_route" "app_to_internet" {
  for_each = var.route_table_ids

  route_table_id         = each.value
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main.id
}
