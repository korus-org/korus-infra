data "aws_caller_identity" "current" {}

locals {
  # 예: { a = { name = "ap-southeast-2a", index = 0 }, c = { name = "ap-southeast-2c", index = 1 } }
  azs = {
    for index, suffix in var.az_suffixes : suffix => {
      name  = "${var.aws_region}${suffix}"
      index = index
    }
  }

  # storage_registry.tf의 버킷과 아래 S3 엔드포인트 정책이 함께 쓰는 이름입니다.
  bucket_suffix      = "${data.aws_caller_identity.current.account_id}-${var.aws_region}"
  deploy_bucket_name = "${var.project}-deploy-${local.bucket_suffix}"
  docs_bucket_name   = "${var.project}-docs-${local.bucket_suffix}"
}

# ------------------------------------------------------------------------------
# 1. VPC와 인터넷 게이트웨이
# ------------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-igw" }
}

# ------------------------------------------------------------------------------
# 2. 퍼블릭 서브넷 — ALB, NAT Gateway (10.42.0.0/24, 10.42.1.0/24)
# ------------------------------------------------------------------------------
resource "aws_subnet" "public" {
  for_each = local.azs

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.value.name
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, each.value.index)
  map_public_ip_on_launch = false

  tags = { Name = "${var.project}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-public" }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# ------------------------------------------------------------------------------
# 3. 앱 서브넷 — 앱 서버, 모니터링 서버 (10.42.10.0/24, 10.42.11.0/24)
#    NAT로 가는 기본 경로는 dev/·demo/가 aws_route로 추가하고 삭제합니다(INFRA-006).
#    여기에 route 블록을 쓰면 그 경로를 지우게 되므로 추가하지 않습니다.
# ------------------------------------------------------------------------------
resource "aws_subnet" "app" {
  for_each = local.azs

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.value.name
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 10 + each.value.index)
  map_public_ip_on_launch = false

  tags = { Name = "${var.project}-app-${each.key}" }
}

resource "aws_route_table" "app" {
  for_each = local.azs

  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-app-${each.key}" }
}

resource "aws_route_table_association" "app" {
  for_each = aws_subnet.app

  subnet_id      = each.value.id
  route_table_id = aws_route_table.app[each.key].id
}

# ------------------------------------------------------------------------------
# 4. DB 서브넷 — RDS (10.42.20.0/24, 10.42.21.0/24)
#    VPC 내부 경로만 둡니다. 인터넷이나 NAT 경로를 추가하지 않습니다.
# ------------------------------------------------------------------------------
resource "aws_subnet" "db" {
  for_each = local.azs

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.value.name
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 20 + each.value.index)
  map_public_ip_on_launch = false

  tags = { Name = "${var.project}-db-${each.key}" }
}

resource "aws_route_table" "db" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.project}-db" }
}

resource "aws_route_table_association" "db" {
  for_each = aws_subnet.db

  subnet_id      = each.value.id
  route_table_id = aws_route_table.db.id
}

# ------------------------------------------------------------------------------
# 5. S3 Gateway Endpoint — 앱 서브넷의 S3 트래픽을 NAT 대신 무료 경로로 보냅니다.
#    같은 리전의 S3 요청은 모두 이 정책을 거치므로, 부팅에 필요한 AWS 관리 버킷도 허용합니다.
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "s3_endpoint" {
  statement {
    sid       = "ListProjectBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = ["arn:aws:s3:::${local.deploy_bucket_name}", "arn:aws:s3:::${local.docs_bucket_name}"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  statement {
    sid       = "ReadDeployBundles"
    actions   = ["s3:GetObject"]
    resources = ["arn:aws:s3:::${local.deploy_bucket_name}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  statement {
    sid       = "ReadWriteDocuments"
    actions   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::${local.docs_bucket_name}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  # ECR 이미지 레이어와 Amazon Linux 2023 패키지(Docker 설치)
  statement {
    sid     = "ReadBootDependencies"
    actions = ["s3:GetObject"]
    resources = [
      "arn:aws:s3:::prod-${var.aws_region}-starport-layer-bucket/*",
      "arn:aws:s3:::al2023-repos-${var.aws_region}-de612dc2/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [for route_table in aws_route_table.app : route_table.id]
  policy            = data.aws_iam_policy_document.s3_endpoint.json

  tags = { Name = "${var.project}-s3" }
}
