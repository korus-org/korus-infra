# AWS에 접속하지 않고 plan만 실행해 앱 서브넷의 인터넷 경로를 확인합니다.
#   terraform init -backend=false && terraform test

provider "aws" {
  region                      = "ap-southeast-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

variables {
  name_prefix     = "korus-dev"
  subnet_id       = "subnet-0000000000000001a"
  route_table_ids = { a = "rtb-0000000000000000a", c = "rtb-0000000000000000c" }
}

override_resource {
  target          = aws_nat_gateway.main
  override_during = plan
  values          = { id = "nat-00000000000000000" }
}

run "nat_routes" {
  command = plan

  assert {
    condition = {
      for k, r in aws_route.app_to_internet : k => [r.route_table_id, r.destination_cidr_block, r.nat_gateway_id]
      } == {
      a = ["rtb-0000000000000000a", "0.0.0.0/0", "nat-00000000000000000"]
      c = ["rtb-0000000000000000c", "0.0.0.0/0", "nat-00000000000000000"]
    }
    error_message = "앱 라우팅 테이블 2개의 기본 경로가 모두 NAT Gateway를 향해야 합니다."
  }
}
