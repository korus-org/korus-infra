# AWS에 접속하지 않고 plan만 실행해 OIDC 역할 5종의 신뢰 정책과 최소 권한 경계를 확인합니다.
#   terraform init -backend=false && terraform test

provider "aws" {
  region                      = "ap-southeast-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

override_data {
  target = data.aws_caller_identity.current
  values = { account_id = "123456789012" }
}

# env_edge_compute 정책이 shared의 VPC·서브넷·라우팅 테이블·보안 그룹·호스팅 영역 ARN을 참조하므로
# plan 단계에서 statement 전체를 검증할 수 있게 가짜 ARN을 채웁니다.
override_resource {
  target          = aws_vpc.main
  override_during = plan
  values          = { arn = "arn:aws:ec2:ap-southeast-2:123456789012:vpc/vpc-00000001" }
}

override_resource {
  target          = aws_subnet.public
  override_during = plan
  values          = { arn = "arn:aws:ec2:ap-southeast-2:123456789012:subnet/subnet-pub0001" }
}

override_resource {
  target          = aws_subnet.app
  override_during = plan
  values          = { arn = "arn:aws:ec2:ap-southeast-2:123456789012:subnet/subnet-app0001" }
}

override_resource {
  target          = aws_route_table.app
  override_during = plan
  values          = { arn = "arn:aws:ec2:ap-southeast-2:123456789012:route-table/rtb-app0001" }
}

override_resource {
  target          = aws_security_group.main
  override_during = plan
  values          = { arn = "arn:aws:ec2:ap-southeast-2:123456789012:security-group/sg-00000001" }
}

override_resource {
  target          = aws_route53_zone.main
  override_during = plan
  values          = { arn = "arn:aws:route53:::hostedzone/Z0000000000001" }
}

variables {
  domain_name = "example.com"
  alert_email = "alert@example.com"
}

run "oidc_trust_policies" {
  command = plan

  assert {
    condition = toset(keys(aws_iam_role.ci)) == toset([
      "infra-plan",
      "infra-shared-apply",
      "infra-dev-lifecycle",
      "infra-demo-apply",
      "backend-deploy",
    ])
    error_message = "OIDC 역할은 정확히 5종이어야 합니다."
  }

  assert {
    condition = alltrue([
      for role in values(aws_iam_role.ci) : role.max_session_duration == 3600
    ])
    error_message = "모든 OIDC 역할의 최대 세션 시간은 1시간(3600초)이어야 합니다."
  }

  assert {
    condition = {
      for name, doc in data.aws_iam_policy_document.ci_trust : name => {
        action    = one(jsondecode(doc.json).Statement).Action
        federated = one(jsondecode(doc.json).Statement).Principal.Federated
        aud       = one(jsondecode(doc.json).Statement).Condition.StringEquals["token.actions.githubusercontent.com:aud"]
        sub       = one(jsondecode(doc.json).Statement).Condition.StringEquals["token.actions.githubusercontent.com:sub"]
        has_like  = contains(keys(one(jsondecode(doc.json).Statement).Condition), "StringLike")
      }
      } == {
      "infra-plan" = {
        action    = "sts:AssumeRoleWithWebIdentity"
        federated = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
        aud       = "sts.amazonaws.com"
        sub       = "repo:korus-org@371805748/korus-infra@1505512580:pull_request"
        has_like  = false
      }
      "infra-shared-apply" = {
        action    = "sts:AssumeRoleWithWebIdentity"
        federated = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
        aud       = "sts.amazonaws.com"
        sub       = "repo:korus-org@371805748/korus-infra@1505512580:environment:shared"
        has_like  = false
      }
      "infra-dev-lifecycle" = {
        action    = "sts:AssumeRoleWithWebIdentity"
        federated = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
        aud       = "sts.amazonaws.com"
        sub       = "repo:korus-org@371805748/korus-infra@1505512580:environment:dev"
        has_like  = false
      }
      "infra-demo-apply" = {
        action    = "sts:AssumeRoleWithWebIdentity"
        federated = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
        aud       = "sts.amazonaws.com"
        sub       = "repo:korus-org@371805748/korus-infra@1505512580:environment:demo"
        has_like  = false
      }
      "backend-deploy" = {
        action    = "sts:AssumeRoleWithWebIdentity"
        federated = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
        aud       = "sts.amazonaws.com"
        sub       = "repo:korus-org@371805748/korus-backend@1505523827:ref:refs/heads/main"
        has_like  = false
      }
    }
    error_message = "OIDC 신뢰 정책의 aud, sub 또는 StringEquals 조건이 설계와 다릅니다."
  }
}

run "github_org_migration" {
  command = plan

  variables {
    github_org             = "next-org"
    github_org_id          = "999999"
    github_infra_repo_id   = "111111"
    github_backend_repo_id = "222222"
  }

  assert {
    condition = alltrue([
      for doc in values(data.aws_iam_policy_document.ci_trust) :
      startswith(one(jsondecode(doc.json).Statement).Condition.StringEquals["token.actions.githubusercontent.com:sub"], "repo:next-org@999999/")
    ])
    error_message = "github_org와 ID 변수를 바꾸면 5개 역할의 신뢰 정책이 모두 새 조직을 가리켜야 합니다."
  }
}

run "github_org_without_immutable_ids" {
  command = plan

  variables {
    github_org             = "legacy-org"
    github_org_id          = ""
    github_infra_repo_id   = ""
    github_backend_repo_id = ""
  }

  assert {
    condition     = one(jsondecode(data.aws_iam_policy_document.ci_trust["backend-deploy"].json).Statement).Condition.StringEquals["token.actions.githubusercontent.com:sub"] == "repo:legacy-org/korus-backend:ref:refs/heads/main"
    error_message = "ID 변수를 비우면 이름 기반 OIDC sub 형식을 사용해야 합니다."
  }
}

run "rejects_stale_org_id_on_migration" {
  command = plan

  variables {
    github_org = "next-org"
  }

  expect_failures = [var.github_org_id]
}

run "rejects_wildcard_github_org" {
  command = plan

  variables {
    github_org    = "korus-org/*"
    github_org_id = ""
  }

  expect_failures = [var.github_org]
}

run "infra_plan_is_read_only" {
  command = plan

  assert {
    condition = !anytrue([
      for stmt in jsondecode(data.aws_iam_policy_document.infra_plan.json).Statement : anytrue([
        for act in flatten([stmt.Action]) :
        can(regex(":(Put|Create|Delete|Update|Modify|Attach|Detach|Terminate|Run|Pass|Send|Start|Stop|Change|Request|Release|Allocate|Authorize|Revoke)", act)) ||
        act == "secretsmanager:GetSecretValue" || act == "kms:Decrypt"
      ])
    ])
    error_message = "infra-plan 역할에는 쓰기 권한이나 비밀값 조회 권한이 없어야 합니다."
  }

  assert {
    condition = !anytrue([
      for stmt in jsondecode(data.aws_iam_policy_document.infra_plan.json).Statement :
      stmt.Sid == "ReadStackStates" && anytrue([
        for r in flatten([stmt.Resource]) : strcontains(r, "bootstrap")
      ])
    ])
    error_message = "infra-plan은 bootstrap 상태를 읽지 않아야 합니다."
  }
}

run "shared_apply_state_and_iam_scope" {
  command = plan

  assert {
    condition = toset(one([
      for stmt in jsondecode(data.aws_iam_policy_document.infra_shared_apply.json).Statement :
      stmt.Resource if stmt.Sid == "ManageSharedState"
      ])) == toset([
      "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/shared/terraform.tfstate",
      "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/shared/terraform.tfstate.tflock",
    ])
    error_message = "infra-shared-apply는 shared 상태와 잠금 파일만 수정해야 합니다."
  }

  assert {
    condition = toset(one([
      for stmt in jsondecode(data.aws_iam_policy_document.infra_shared_apply.json).Statement :
      stmt.Resource if stmt.Sid == "ManageProjectCiRolesAndPolicies"
      ])) == toset([
      "arn:aws:iam::123456789012:role/korus-*",
      "arn:aws:iam::123456789012:policy/korus-*",
    ])
    error_message = "infra-shared-apply의 IAM 권한은 korus-* 역할·정책으로 제한해야 합니다."
  }

  assert {
    condition = one([
      for stmt in jsondecode(data.aws_iam_policy_document.infra_shared_apply.json).Statement :
      stmt.Condition.ArnLike["iam:PolicyARN"] if stmt.Sid == "AttachProjectCiPolicies"
    ]) == "arn:aws:iam::123456789012:policy/korus-*"
    error_message = "infra-shared-apply는 korus-* 정책만 역할에 연결할 수 있어야 합니다."
  }
}

run "dev_and_demo_are_isolated" {
  command = plan

  assert {
    condition = {
      for env, doc in data.aws_iam_policy_document.env_state_read : env => toset(one([
        for stmt in jsondecode(doc.json).Statement : stmt.Resource if stmt.Sid == "ManageEnvState"
      ]))
      } == {
      dev = toset([
        "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/dev/terraform.tfstate",
        "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/dev/terraform.tfstate.tflock",
      ])
      demo = toset([
        "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/demo/terraform.tfstate",
        "arn:aws:s3:::korus-tfstate-123456789012-ap-southeast-2/demo/terraform.tfstate.tflock",
      ])
    }
    error_message = "dev와 demo 역할은 각자 자신의 state 키만 수정할 수 있어야 합니다."
  }

  assert {
    condition = alltrue([
      for env, doc in data.aws_iam_policy_document.env_edge_compute :
      one([
        for c in one([for s in doc.statement : s.condition if s.sid == "ModifyDeleteEnvEc2Resources"]) :
        tolist(c.values) if c.variable == "aws:ResourceTag/Project"
      ]) == tolist(["korus"]) &&
      one([
        for c in one([for s in doc.statement : s.condition if s.sid == "ModifyDeleteEnvEc2Resources"]) :
        tolist(c.values) if c.variable == "aws:ResourceTag/Environment"
      ]) == tolist([env])
    ])
    error_message = "EC2·NAT·EIP·Launch Template 삭제·수정 권한은 자기 환경 태그로 제한해야 합니다."
  }

  assert {
    condition = alltrue([
      for env, doc in data.aws_iam_policy_document.env_data_iam :
      one([for s in jsondecode(doc.json).Statement : s.Resource if s.Sid == "PassEnvInstanceRolesToEc2"]) == "arn:aws:iam::123456789012:role/korus-${env}-*" &&
      one([for s in jsondecode(doc.json).Statement : s.Condition.StringEquals["iam:PassedToService"] if s.Sid == "PassEnvInstanceRolesToEc2"]) == "ec2.amazonaws.com"
    ])
    error_message = "iam:PassRole은 자기 환경 EC2 역할과 ec2.amazonaws.com으로 제한해야 합니다."
  }

  assert {
    condition = alltrue([
      for env, doc in data.aws_iam_policy_document.env_data_iam :
      one([for s in jsondecode(doc.json).Statement : s.Resource if s.Sid == "AttachSsmCorePolicyToEnvRoles"]) == "arn:aws:iam::123456789012:role/korus-${env}-*" &&
      one([for s in jsondecode(doc.json).Statement : s.Condition.ArnEquals["iam:PolicyARN"] if s.Sid == "AttachSsmCorePolicyToEnvRoles"]) == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
    ])
    error_message = "관리형 정책 연결은 AmazonSSMManagedInstanceCore만 허용해야 합니다."
  }

  assert {
    condition = !anytrue([
      for doc in concat(
        values(data.aws_iam_policy_document.env_state_read),
        values(data.aws_iam_policy_document.env_edge_compute),
        values(data.aws_iam_policy_document.env_data_iam),
        ) : anytrue([
          for stmt in doc.statement : contains(tolist(stmt.actions), "secretsmanager:GetSecretValue")
      ])
    ])
    error_message = "환경 배포 역할은 Secrets Manager의 비밀값을 직접 읽지 않아야 합니다."
  }
}

run "backend_deploy_scope" {
  command = plan

  assert {
    condition = one([
      for stmt in jsondecode(data.aws_iam_policy_document.backend_deploy.json).Statement :
      stmt.Resource if stmt.Sid == "SendCommandDocument"
    ]) == "arn:aws:ssm:ap-southeast-2::document/AWS-RunShellScript"
    error_message = "SSM SendCommand는 AWS-RunShellScript 문서만 허용해야 합니다."
  }

  assert {
    condition = one([
      for stmt in jsondecode(data.aws_iam_policy_document.backend_deploy.json).Statement :
      stmt.Condition.StringEquals if stmt.Sid == "SendCommandToTaggedServers"
      ]) == {
      "ssm:resourceTag/Project"     = "korus"
      "ssm:resourceTag/Environment" = ["dev", "demo"]
      "ssm:resourceTag/Role"        = ["app", "monitoring"]
    }
    error_message = "SSM SendCommand 대상 서버는 Project·Environment·Role 태그로 제한해야 합니다."
  }

  assert {
    condition = !anytrue([
      for stmt in jsondecode(data.aws_iam_policy_document.backend_deploy.json).Statement :
      contains(flatten([stmt.Action]), "s3:DeleteObject") ||
      anytrue([
        for r in flatten([stmt.Resource]) :
        strcontains(r, "korus-docs-") || strcontains(r, "korus-tfstate-")
      ])
    ])
    error_message = "backend-deploy는 문서·상태 버킷에 접근하거나 S3 객체를 삭제할 수 없어야 합니다."
  }
}

run "no_wildcard_actions_and_within_aws_policy_limits" {
  command = plan

  assert {
    condition = alltrue([
      for doc in concat(
        [
          data.aws_iam_policy_document.infra_plan,
          data.aws_iam_policy_document.infra_shared_apply,
          data.aws_iam_policy_document.backend_deploy,
        ],
        values(data.aws_iam_policy_document.env_state_read),
        values(data.aws_iam_policy_document.env_edge_compute),
        values(data.aws_iam_policy_document.env_data_iam),
        ) : !anytrue([
          for stmt in doc.statement : anytrue([
            for act in stmt.actions :
            act == "*" || endswith(act, ":*")
          ])
      ])
    ])
    error_message = "어떤 역할에도 * 또는 service:* 같은 와일드카드 액션이 없어야 합니다."
  }

  # 인라인 정책 한도: 역할당 10,240자
  assert {
    condition = alltrue([
      for doc in [
        data.aws_iam_policy_document.infra_plan,
        data.aws_iam_policy_document.infra_shared_apply,
        data.aws_iam_policy_document.backend_deploy,
      ] : length(doc.minified_json) <= 10240
    ])
    error_message = "인라인 정책은 AWS 역할당 한도(10,240자) 이내여야 합니다."
  }

  # 고객 관리형 정책 한도: 정책당 6,144자
  assert {
    condition = alltrue([
      for doc in concat(
        values(data.aws_iam_policy_document.env_state_read),
        values(data.aws_iam_policy_document.env_data_iam),
      ) : length(doc.minified_json) <= 6144
    ])
    error_message = "env_state_read·env_data_iam 관리형 정책은 AWS 한도(6,144자) 이내여야 합니다."
  }

  assert {
    condition = alltrue([
      for doc in values(data.aws_iam_policy_document.env_edge_compute) :
      length(jsonencode({
        Version = "2012-10-17"
        Statement = [
          for s in doc.statement : merge(
            {
              Sid      = s.sid
              Effect   = coalesce(s.effect, "Allow")
              Action   = s.actions
              Resource = s.resources
            },
            length(s.condition) > 0 ? { Condition = { for c in s.condition : c.variable => c.values } } : {},
          )
        ]
      })) <= 6144
    ])
    error_message = "env_edge_compute 관리형 정책은 AWS 한도(6,144자) 이내여야 합니다."
  }
}

run "seoul_region_uses_region_variable" {
  command = plan

  variables {
    aws_region = "ap-northeast-2"
  }

  override_resource {
    target          = aws_vpc.main
    override_during = plan
    values          = { arn = "arn:aws:ec2:ap-northeast-2:123456789012:vpc/vpc-00000002" }
  }

  override_resource {
    target          = aws_subnet.public
    override_during = plan
    values          = { arn = "arn:aws:ec2:ap-northeast-2:123456789012:subnet/subnet-pub0002" }
  }

  override_resource {
    target          = aws_subnet.app
    override_during = plan
    values          = { arn = "arn:aws:ec2:ap-northeast-2:123456789012:subnet/subnet-app0002" }
  }

  override_resource {
    target          = aws_route_table.app
    override_during = plan
    values          = { arn = "arn:aws:ec2:ap-northeast-2:123456789012:route-table/rtb-app0002" }
  }

  override_resource {
    target          = aws_security_group.main
    override_during = plan
    values          = { arn = "arn:aws:ec2:ap-northeast-2:123456789012:security-group/sg-00000002" }
  }

  assert {
    condition = alltrue([
      for doc in [
        data.aws_iam_policy_document.infra_plan,
        data.aws_iam_policy_document.infra_shared_apply,
        data.aws_iam_policy_document.env_state_read["dev"],
        data.aws_iam_policy_document.env_edge_compute["dev"],
        data.aws_iam_policy_document.env_data_iam["dev"],
        data.aws_iam_policy_document.backend_deploy,
      ] : !strcontains(jsonencode(doc.statement), "ap-southeast-2") && strcontains(jsonencode(doc.statement), "ap-northeast-2")
    ])
    error_message = "리전을 서울로 바꾸면 모든 IAM 정책 ARN도 ap-northeast-2를 사용해야 합니다."
  }
}
