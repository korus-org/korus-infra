# 앱 서브넷에서 인터넷으로 나가는 경로입니다. 비용을 줄이려고 NAT Gateway 1개를 두 가용 영역이 함께 씁니다.
# 켜 둔 시간만큼 요금이 나가므로 환경을 지울 때 EIP와 경로까지 함께 삭제합니다.

locals {
  name_prefix = "${var.project}-${var.environment}"

  # 예: ap-southeast-2a → a. shared의 서브넷 맵이 이 접미사를 키로 씁니다.
  primary_az_suffix = substr(var.primary_availability_zone, -1, 1)
}

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = { Name = "${local.name_prefix}-nat" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = var.public_subnet_ids[local.primary_az_suffix]

  tags = { Name = "${local.name_prefix}-nat" }
}

# 라우팅 테이블은 shared에 있고 기본 경로만 여기서 추가합니다.
# 다른 환경이 이미 켜져 있으면 같은 경로가 있어 생성이 실패합니다.
resource "aws_route" "app_to_internet" {
  for_each = var.app_route_table_ids

  route_table_id         = each.value
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.main.id
}
