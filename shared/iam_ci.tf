# GitHub Actions가 장기 Access Key 없이 AWS에 접근하도록 OIDC 역할 5종을 분리합니다. (INFRA-005)
# 각 역할은 신뢰 정책에서 조직·저장소·브랜치 또는 GitHub Environment를 정확히 일치(StringEquals)로 제한합니다.
# 환경 기반 역할(shared, dev, demo)을 쓰려면 GitHub Environment의 배포 브랜치 정책을 main으로만 제한해야 합니다.

locals {
  account_id = data.aws_caller_identity.current.account_id

  github_oidc_provider_arn = (
    var.github_oidc_provider_arn != ""
    ? var.github_oidc_provider_arn
    : "arn:aws:iam::${local.account_id}:oidc-provider/token.actions.githubusercontent.com"
  )

  tfstate_bucket_name = (
    var.tfstate_bucket_name != ""
    ? var.tfstate_bucket_name
    : "${var.project}-tfstate-${local.bucket_suffix}"
  )
  tfstate_bucket_arn = "arn:aws:s3:::${local.tfstate_bucket_name}"

  deploy_bucket_arn = "arn:aws:s3:::${aws_s3_bucket.main["deploy"].bucket}"
  docs_bucket_arn   = "arn:aws:s3:::${aws_s3_bucket.main["docs"].bucket}"
  backend_ecr_arn   = "arn:aws:ecr:${var.aws_region}:${local.account_id}:repository/${aws_ecr_repository.backend.name}"
  alerts_topic_arn  = "arn:aws:sns:${var.aws_region}:${local.account_id}:${aws_sns_topic.alerts.name}"
  digest_param_arns = [
    for p in aws_ssm_parameter.backend_image_digest :
    "arn:aws:ssm:${var.aws_region}:${local.account_id}:parameter${p.name}"
  ]

  # GitHub OIDC 불변 주체(use_immutable_subject = true)가 켜진 저장소는
  # repo:<org>@<org_id>/<repo>@<repo_id> 접두사를 사용합니다.
  github_org_subject          = var.github_org_id != "" ? "${var.github_org}@${var.github_org_id}" : var.github_org
  github_infra_repo_subject   = var.github_infra_repo_id != "" ? "${var.github_infra_repo}@${var.github_infra_repo_id}" : var.github_infra_repo
  github_backend_repo_subject = var.github_backend_repo_id != "" ? "${var.github_backend_repo}@${var.github_backend_repo_id}" : var.github_backend_repo

  infra_sub_prefix   = "repo:${local.github_org_subject}/${local.github_infra_repo_subject}"
  backend_sub_prefix = "repo:${local.github_org_subject}/${local.github_backend_repo_subject}"

  ci_roles = {
    "infra-plan" = {
      description = "GitHub Actions OIDC role for read-only Terraform plan on PRs"
      subject     = "${local.infra_sub_prefix}:pull_request"
    }
    "infra-shared-apply" = {
      description = "GitHub Actions OIDC role for applying shared Terraform stack"
      subject     = "${local.infra_sub_prefix}:environment:shared"
    }
    "infra-dev-lifecycle" = {
      description = "GitHub Actions OIDC role for creating and destroying dev Terraform stack"
      subject     = "${local.infra_sub_prefix}:environment:dev"
    }
    "infra-demo-apply" = {
      description = "GitHub Actions OIDC role for managing demo Terraform stack"
      subject     = "${local.infra_sub_prefix}:environment:demo"
    }
    "backend-deploy" = {
      description = "GitHub Actions OIDC role for pushing backend images and deploying via SSM"
      subject     = "${local.backend_sub_prefix}:ref:refs/heads/main"
    }
  }

  env_role_names = {
    dev  = "infra-dev-lifecycle"
    demo = "infra-demo-apply"
  }
}

# ------------------------------------------------------------------------------
# 1. OIDC 신뢰 정책과 역할 5종
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "ci_trust" {
  for_each = local.ci_roles

  statement {
    sid     = "GitHubActionsOidc"
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [each.value.subject]
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each = local.ci_roles

  name                 = "${var.project}-${each.key}"
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.ci_trust[each.key].json
  max_session_duration = 3600

  tags = { Name = "${var.project}-${each.key}" }
}

# ------------------------------------------------------------------------------
# 2. infra-plan — PR plan 전용 읽기 권한 (State 쓰기·비밀값 읽기 없음, -lock=false 사용)
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "infra_plan" {
  statement {
    sid       = "ReadStateBucketList"
    actions   = ["s3:ListBucket"]
    resources = [local.tfstate_bucket_arn]
  }

  statement {
    sid     = "ReadStackStates"
    actions = ["s3:GetObject"]
    resources = [
      "${local.tfstate_bucket_arn}/shared/*",
      "${local.tfstate_bucket_arn}/dev/*",
      "${local.tfstate_bucket_arn}/demo/*",
    ]
  }

  statement {
    sid = "ReadProjectBucketConfig"
    actions = [
      "s3:ListBucket",
      "s3:GetAccelerateConfiguration",
      "s3:GetBucketAcl",
      "s3:GetBucketCORS",
      "s3:GetBucketLocation",
      "s3:GetBucketLogging",
      "s3:GetBucketObjectLockConfiguration",
      "s3:GetBucketOwnershipControls",
      "s3:GetBucketPolicy",
      "s3:GetBucketPublicAccessBlock",
      "s3:GetBucketRequestPayment",
      "s3:GetBucketTagging",
      "s3:GetBucketVersioning",
      "s3:GetBucketWebsite",
      "s3:GetEncryptionConfiguration",
      "s3:GetLifecycleConfiguration",
      "s3:GetReplicationConfiguration",
    ]
    resources = [local.deploy_bucket_arn, local.docs_bucket_arn]
  }

  statement {
    sid = "ReadEcrRepository"
    actions = [
      "ecr:DescribeRepositories",
      "ecr:GetLifecyclePolicy",
      "ecr:GetRepositoryPolicy",
      "ecr:ListTagsForResource",
    ]
    resources = [local.backend_ecr_arn]
  }

  statement {
    sid = "ReadNonSecretParameters"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:ListTagsForResource",
    ]
    resources = concat(
      local.digest_param_arns,
      ["arn:aws:ssm:${var.aws_region}::parameter/aws/service/ami-amazon-linux-latest/*"],
    )
  }

  statement {
    sid = "ReadObservabilityResources"
    actions = [
      "sns:GetTopicAttributes",
      "sns:GetSubscriptionAttributes",
      "sns:ListSubscriptionsByTopic",
      "sns:ListTagsForResource",
    ]
    resources = [
      local.alerts_topic_arn,
      "${local.alerts_topic_arn}:*",
    ]
  }

  statement {
    sid = "ReadIamMetadata"
    actions = [
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListRoleTags",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
      "iam:GetInstanceProfile",
      "iam:ListInstanceProfilesForRole",
      "iam:GetOpenIDConnectProvider",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${var.project}-*",
      "arn:aws:iam::${local.account_id}:instance-profile/${var.project}-*",
      "arn:aws:iam::${local.account_id}:policy/${var.project}-*",
      local.github_oidc_provider_arn,
    ]
  }

  statement {
    sid = "DescribeInfrastructure"
    actions = [
      "ec2:DescribeAccountAttributes",
      "ec2:DescribeAddresses",
      "ec2:DescribeAddressesAttribute",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeImages",
      "ec2:DescribeInstanceAttribute",
      "ec2:DescribeInstanceCreditSpecifications",
      "ec2:DescribeInstances",
      "ec2:DescribeInstanceTypes",
      "ec2:DescribeInternetGateways",
      "ec2:DescribeKeyPairs",
      "ec2:DescribeLaunchTemplates",
      "ec2:DescribeLaunchTemplateVersions",
      "ec2:DescribeNatGateways",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribePrefixLists",
      "ec2:DescribeRouteTables",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSecurityGroupRules",
      "ec2:DescribeSnapshots",
      "ec2:DescribeSubnets",
      "ec2:DescribeTags",
      "ec2:DescribeVolumes",
      "ec2:DescribeVpcAttribute",
      "ec2:DescribeVpcEndpoints",
      "ec2:DescribeVpcs",
      "ec2:GetEbsDefaultKmsKeyId",
      "ec2:GetEbsEncryptionByDefault",
      "autoscaling:DescribeAutoScalingGroups",
      "autoscaling:DescribeInstanceRefreshes",
      "autoscaling:DescribeLifecycleHooks",
      "autoscaling:DescribeLoadBalancerTargetGroups",
      "autoscaling:DescribeNotificationConfigurations",
      "autoscaling:DescribePolicies",
      "autoscaling:DescribeScalingActivities",
      "autoscaling:DescribeTags",
      "autoscaling:DescribeTrafficSources",
      "autoscaling:DescribeWarmPool",
      "elasticloadbalancing:DescribeListenerAttributes",
      "elasticloadbalancing:DescribeListenerCertificates",
      "elasticloadbalancing:DescribeListeners",
      "elasticloadbalancing:DescribeLoadBalancerAttributes",
      "elasticloadbalancing:DescribeLoadBalancers",
      "elasticloadbalancing:DescribeRules",
      "elasticloadbalancing:DescribeTags",
      "elasticloadbalancing:DescribeTargetGroupAttributes",
      "elasticloadbalancing:DescribeTargetGroups",
      "elasticloadbalancing:DescribeTargetHealth",
      "elasticloadbalancing:DescribeTrustStores",
      "rds:DescribeDBEngineVersions",
      "rds:DescribeDBInstances",
      "rds:DescribeDBParameterGroups",
      "rds:DescribeDBParameters",
      "rds:DescribeDBSnapshots",
      "rds:DescribeDBSubnetGroups",
      "rds:ListTagsForResource",
      "route53:GetChange",
      "route53:GetHostedZone",
      "route53:ListHostedZones",
      "route53:ListResourceRecordSets",
      "route53:ListTagsForResource",
      "acm:DescribeCertificate",
      "acm:GetCertificate",
      "acm:ListTagsForCertificate",
      "logs:DescribeLogGroups",
      "logs:ListTagsForResource",
      "logs:ListTagsLogGroup",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListTagsForResource",
      "ssm:DescribeParameters",
      "secretsmanager:DescribeSecret",
      "secretsmanager:ListTagsForResource",
      "kms:DescribeKey",
      "kms:ListAliases",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "infra_plan" {
  name   = "${var.project}-infra-plan"
  role   = aws_iam_role.ci["infra-plan"].id
  policy = data.aws_iam_policy_document.infra_plan.json
}

# ------------------------------------------------------------------------------
# 3. infra-shared-apply — shared/ 계층 적용 전용 (shared state만 수정, dev/demo/bootstrap 차단)
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "infra_shared_apply" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.tfstate_bucket_arn]
  }

  statement {
    sid     = "ManageSharedState"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "${local.tfstate_bucket_arn}/shared/terraform.tfstate",
      "${local.tfstate_bucket_arn}/shared/terraform.tfstate.tflock",
    ]
  }

  statement {
    sid = "DescribeSharedResources"
    actions = [
      "ec2:DescribeAccountAttributes",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeInternetGateways",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribePrefixLists",
      "ec2:DescribeRouteTables",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSecurityGroupRules",
      "ec2:DescribeSubnets",
      "ec2:DescribeTags",
      "ec2:DescribeVpcAttribute",
      "ec2:DescribeVpcEndpoints",
      "ec2:DescribeVpcs",
      "route53:GetChange",
      "route53:ListHostedZones",
      "ssm:DescribeParameters",
      "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }

  statement {
    sid = "ManageSharedNetwork"
    actions = [
      "ec2:CreateVpc",
      "ec2:DeleteVpc",
      "ec2:ModifyVpcAttribute",
      "ec2:CreateInternetGateway",
      "ec2:DeleteInternetGateway",
      "ec2:AttachInternetGateway",
      "ec2:DetachInternetGateway",
      "ec2:CreateSubnet",
      "ec2:DeleteSubnet",
      "ec2:ModifySubnetAttribute",
      "ec2:CreateRouteTable",
      "ec2:DeleteRouteTable",
      "ec2:AssociateRouteTable",
      "ec2:DisassociateRouteTable",
      "ec2:CreateRoute",
      "ec2:ReplaceRoute",
      "ec2:DeleteRoute",
      "ec2:CreateVpcEndpoint",
      "ec2:ModifyVpcEndpoint",
      "ec2:DeleteVpcEndpoints",
      "ec2:CreateSecurityGroup",
      "ec2:DeleteSecurityGroup",
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
      "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]
    resources = [
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:vpc/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:internet-gateway/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:subnet/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:route-table/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:vpc-endpoint/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:security-group/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:security-group-rule/*",
    ]
  }

  statement {
    sid = "ManageDnsAndCertificate"
    actions = [
      "route53:CreateHostedZone",
      "route53:DeleteHostedZone",
      "route53:GetHostedZone",
      "route53:UpdateHostedZoneComment",
      "route53:ChangeResourceRecordSets",
      "route53:ListResourceRecordSets",
      "route53:ChangeTagsForResource",
      "route53:ListTagsForResource",
      "acm:RequestCertificate",
      "acm:DeleteCertificate",
      "acm:DescribeCertificate",
      "acm:GetCertificate",
      "acm:AddTagsToCertificate",
      "acm:RemoveTagsFromCertificate",
      "acm:ListTagsForCertificate",
    ]
    resources = [
      "arn:aws:route53:::hostedzone/*",
      "arn:aws:acm:${var.aws_region}:${local.account_id}:certificate/*",
    ]
  }

  statement {
    sid = "ManageProjectBuckets"
    actions = [
      "s3:CreateBucket",
      "s3:DeleteBucket",
      "s3:ListBucket",
      "s3:GetAccelerateConfiguration",
      "s3:GetBucketAcl",
      "s3:GetBucketCORS",
      "s3:GetBucketLocation",
      "s3:GetBucketLogging",
      "s3:GetBucketObjectLockConfiguration",
      "s3:GetBucketOwnershipControls",
      "s3:GetBucketPolicy",
      "s3:GetBucketPublicAccessBlock",
      "s3:GetBucketRequestPayment",
      "s3:GetBucketTagging",
      "s3:GetBucketVersioning",
      "s3:GetBucketWebsite",
      "s3:GetEncryptionConfiguration",
      "s3:GetLifecycleConfiguration",
      "s3:GetReplicationConfiguration",
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutBucketPolicy",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketTagging",
      "s3:DeleteBucketTagging",
    ]
    resources = [local.deploy_bucket_arn, local.docs_bucket_arn]
  }

  statement {
    sid = "ManageEcrRepository"
    actions = [
      "ecr:CreateRepository",
      "ecr:DeleteRepository",
      "ecr:DescribeRepositories",
      "ecr:PutImageTagMutability",
      "ecr:PutImageScanningConfiguration",
      "ecr:PutLifecyclePolicy",
      "ecr:GetLifecyclePolicy",
      "ecr:DeleteLifecyclePolicy",
      "ecr:GetRepositoryPolicy",
      "ecr:TagResource",
      "ecr:UntagResource",
      "ecr:ListTagsForResource",
    ]
    resources = [local.backend_ecr_arn]
  }

  statement {
    sid = "ManageDigestParameters"
    actions = [
      "ssm:PutParameter",
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:DeleteParameter",
      "ssm:AddTagsToResource",
      "ssm:RemoveTagsFromResource",
      "ssm:ListTagsForResource",
    ]
    resources = local.digest_param_arns
  }

  statement {
    sid = "ManageLogGroups"
    actions = [
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:PutRetentionPolicy",
      "logs:DeleteRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
      "logs:ListTagsForResource",
      "logs:TagLogGroup",
      "logs:ListTagsLogGroup",
    ]
    resources = [
      "arn:aws:logs:${var.aws_region}:${local.account_id}:log-group:/${var.project}/*",
    ]
  }

  statement {
    sid = "ManageAlertsTopic"
    actions = [
      "sns:CreateTopic",
      "sns:DeleteTopic",
      "sns:GetTopicAttributes",
      "sns:SetTopicAttributes",
      "sns:Subscribe",
      "sns:Unsubscribe",
      "sns:GetSubscriptionAttributes",
      "sns:SetSubscriptionAttributes",
      "sns:ListSubscriptionsByTopic",
      "sns:TagResource",
      "sns:UntagResource",
      "sns:ListTagsForResource",
    ]
    resources = [
      local.alerts_topic_arn,
      "${local.alerts_topic_arn}:*",
    ]
  }

  # shared/iam_ci.tf 자체를 반영할 수 있도록 프로젝트 접두사 역할·정책에만 한정합니다.
  statement {
    sid = "ManageProjectCiRolesAndPolicies"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:ListRoleTags",
      "iam:CreatePolicy",
      "iam:DeletePolicy",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:ListPolicyVersions",
      "iam:CreatePolicyVersion",
      "iam:DeletePolicyVersion",
      "iam:TagPolicy",
      "iam:UntagPolicy",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${var.project}-*",
      "arn:aws:iam::${local.account_id}:policy/${var.project}-*",
    ]
  }

  statement {
    sid       = "AttachProjectCiPolicies"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-*"]

    condition {
      test     = "ArnLike"
      variable = "iam:PolicyARN"
      values   = ["arn:aws:iam::${local.account_id}:policy/${var.project}-*"]
    }
  }
}

resource "aws_iam_role_policy" "infra_shared_apply" {
  name   = "${var.project}-infra-shared-apply"
  role   = aws_iam_role.ci["infra-shared-apply"].id
  policy = data.aws_iam_policy_document.infra_shared_apply.json
}

# ------------------------------------------------------------------------------
# 4. infra-dev-lifecycle · infra-demo-apply — 환경별 상태·리소스 완전 격리
#    AWS 인라인 정책 한도(10,240자)를 넘지 않도록 영역별 관리형 정책 3개로 나눠 연결합니다.
#    dev 역할은 demo 상태와 리소스에 접근할 수 없고, 둘 다 shared/bootstrap 상태를 수정할 수 없습니다.
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "env_state_read" {
  for_each = local.env_role_names

  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.tfstate_bucket_arn]
  }

  statement {
    sid       = "ReadSharedState"
    actions   = ["s3:GetObject"]
    resources = ["${local.tfstate_bucket_arn}/shared/terraform.tfstate"]
  }

  statement {
    sid     = "ManageEnvState"
    actions = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [
      "${local.tfstate_bucket_arn}/${each.key}/terraform.tfstate",
      "${local.tfstate_bucket_arn}/${each.key}/terraform.tfstate.tflock",
    ]
  }

  # 워커 mTLS(enable_worker_mtls = true) 신뢰 저장소 생성 시 공개 CA 번들만 읽습니다.
  statement {
    sid     = "ReadWorkerCaBundle"
    actions = ["s3:GetObject"]
    resources = [
      "${local.docs_bucket_arn}/ca/*",
      "${local.deploy_bucket_arn}/ca/*",
    ]
  }

  statement {
    sid     = "ReadPublicAmiParameters"
    actions = ["ssm:GetParameter"]
    resources = [
      "arn:aws:ssm:${var.aws_region}::parameter/aws/service/ami-amazon-linux-latest/*",
    ]
  }

  statement {
    sid = "DescribeEnvResources"
    actions = [
      "ec2:DescribeAccountAttributes",
      "ec2:DescribeAddresses",
      "ec2:DescribeAddressesAttribute",
      "ec2:DescribeAvailabilityZones",
      "ec2:DescribeImages",
      "ec2:DescribeInstanceAttribute",
      "ec2:DescribeInstanceCreditSpecifications",
      "ec2:DescribeInstances",
      "ec2:DescribeInstanceStatus",
      "ec2:DescribeInstanceTypes",
      "ec2:DescribeKeyPairs",
      "ec2:DescribeLaunchTemplates",
      "ec2:DescribeLaunchTemplateVersions",
      "ec2:DescribeNatGateways",
      "ec2:DescribeNetworkInterfaces",
      "ec2:DescribeRouteTables",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSecurityGroupRules",
      "ec2:DescribeSnapshots",
      "ec2:DescribeSubnets",
      "ec2:DescribeTags",
      "ec2:DescribeVolumes",
      "ec2:DescribeVpcs",
      "ec2:GetEbsDefaultKmsKeyId",
      "ec2:GetEbsEncryptionByDefault",
      "autoscaling:DescribeAutoScalingGroups",
      "autoscaling:DescribeInstanceRefreshes",
      "autoscaling:DescribeLifecycleHooks",
      "autoscaling:DescribeLoadBalancerTargetGroups",
      "autoscaling:DescribeNotificationConfigurations",
      "autoscaling:DescribePolicies",
      "autoscaling:DescribeScalingActivities",
      "autoscaling:DescribeTags",
      "autoscaling:DescribeTrafficSources",
      "autoscaling:DescribeWarmPool",
      "elasticloadbalancing:DescribeListenerAttributes",
      "elasticloadbalancing:DescribeListenerCertificates",
      "elasticloadbalancing:DescribeListeners",
      "elasticloadbalancing:DescribeLoadBalancerAttributes",
      "elasticloadbalancing:DescribeLoadBalancers",
      "elasticloadbalancing:DescribeRules",
      "elasticloadbalancing:DescribeTags",
      "elasticloadbalancing:DescribeTargetGroupAttributes",
      "elasticloadbalancing:DescribeTargetGroups",
      "elasticloadbalancing:DescribeTargetHealth",
      "elasticloadbalancing:DescribeTrustStores",
      "rds:DescribeDBEngineVersions",
      "rds:DescribeDBInstances",
      "rds:DescribeDBParameterGroups",
      "rds:DescribeDBParameters",
      "rds:DescribeDBSnapshots",
      "rds:DescribeDBSubnetGroups",
      "rds:ListTagsForResource",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListTagsForResource",
      "route53:GetChange",
    ]
    resources = ["*"]
  }
}

data "aws_iam_policy_document" "env_edge_compute" {
  for_each = local.env_role_names

  # 앱 라우팅 테이블의 NAT 기본 경로만 관리합니다. 퍼블릭·DB 라우팅 테이블은 건드리지 않습니다.
  statement {
    sid       = "ManageAppNatRoutes"
    actions   = ["ec2:CreateRoute", "ec2:ReplaceRoute", "ec2:DeleteRoute"]
    resources = [for rt in aws_route_table.app : rt.arn]
  }

  # 워커 mTLS 8443 인바운드 규칙은 ALB 보안 그룹에만 허용합니다.
  statement {
    sid = "ManageAlbWorkerRule"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:ModifySecurityGroupRules",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
    ]
    resources = [
      aws_security_group.main["alb"].arn,
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:security-group-rule/*",
    ]
  }

  statement {
    sid = "CreateEnvEc2Resources"
    actions = [
      "ec2:AllocateAddress",
      "ec2:CreateNatGateway",
      "ec2:CreateLaunchTemplate",
      "ec2:RunInstances",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]
    resources = concat(
      [
        aws_vpc.main.arn,
        aws_security_group.main["app"].arn,
        aws_security_group.main["monitor"].arn,
        "arn:aws:ec2:${var.aws_region}::image/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:elastic-ip/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:natgateway/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:launch-template/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:instance/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:volume/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:network-interface/*",
        "arn:aws:ec2:${var.aws_region}:${local.account_id}:security-group-rule/*",
      ],
      [for s in aws_subnet.public : s.arn],
      [for s in aws_subnet.app : s.arn],
    )
  }

  # EC2·NAT·EIP·Launch Template의 수정·삭제는 자기 환경 태그가 붙은 리소스만 허용합니다.
  statement {
    sid = "ModifyDeleteEnvEc2Resources"
    actions = [
      "ec2:ReleaseAddress",
      "ec2:DeleteNatGateway",
      "ec2:CreateLaunchTemplateVersion",
      "ec2:DeleteLaunchTemplate",
      "ec2:DeleteLaunchTemplateVersions",
      "ec2:ModifyLaunchTemplate",
      "ec2:StartInstances",
      "ec2:StopInstances",
      "ec2:TerminateInstances",
      "ec2:ModifyInstanceAttribute",
      "ec2:ModifyInstanceCreditSpecification",
      "ec2:ModifyInstanceMetadataOptions",
    ]
    resources = [
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:elastic-ip/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:natgateway/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:launch-template/*",
      "arn:aws:ec2:${var.aws_region}:${local.account_id}:instance/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.project]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = [each.key]
    }
  }

  statement {
    sid = "ManageEnvAutoScaling"
    actions = [
      "autoscaling:CreateAutoScalingGroup",
      "autoscaling:UpdateAutoScalingGroup",
      "autoscaling:DeleteAutoScalingGroup",
      "autoscaling:AttachLoadBalancerTargetGroups",
      "autoscaling:DetachLoadBalancerTargetGroups",
      "autoscaling:PutScalingPolicy",
      "autoscaling:DeletePolicy",
      "autoscaling:CreateOrUpdateTags",
      "autoscaling:DeleteTags",
      "autoscaling:StartInstanceRefresh",
      "autoscaling:CancelInstanceRefresh",
      "autoscaling:PutLifecycleHook",
      "autoscaling:DeleteLifecycleHook",
      "autoscaling:EnableMetricsCollection",
      "autoscaling:DisableMetricsCollection",
    ]
    resources = [
      "arn:aws:autoscaling:${var.aws_region}:${local.account_id}:autoScalingGroup:*:autoScalingGroupName/${var.project}-${each.key}*",
    ]
  }

  statement {
    sid = "ManageEnvAlb"
    actions = [
      "elasticloadbalancing:CreateLoadBalancer",
      "elasticloadbalancing:DeleteLoadBalancer",
      "elasticloadbalancing:ModifyLoadBalancerAttributes",
      "elasticloadbalancing:SetSecurityGroups",
      "elasticloadbalancing:SetSubnets",
      "elasticloadbalancing:CreateTargetGroup",
      "elasticloadbalancing:DeleteTargetGroup",
      "elasticloadbalancing:ModifyTargetGroup",
      "elasticloadbalancing:ModifyTargetGroupAttributes",
      "elasticloadbalancing:RegisterTargets",
      "elasticloadbalancing:DeregisterTargets",
      "elasticloadbalancing:CreateListener",
      "elasticloadbalancing:DeleteListener",
      "elasticloadbalancing:ModifyListener",
      "elasticloadbalancing:ModifyListenerAttributes",
      "elasticloadbalancing:CreateRule",
      "elasticloadbalancing:DeleteRule",
      "elasticloadbalancing:ModifyRule",
      "elasticloadbalancing:SetRulePriorities",
      "elasticloadbalancing:CreateTrustStore",
      "elasticloadbalancing:DeleteTrustStore",
      "elasticloadbalancing:ModifyTrustStore",
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
    ]
    resources = [
      "arn:aws:elasticloadbalancing:${var.aws_region}:${local.account_id}:loadbalancer/app/${var.project}-${each.key}/*",
      "arn:aws:elasticloadbalancing:${var.aws_region}:${local.account_id}:targetgroup/${var.project}-${each.key}-*/*",
      "arn:aws:elasticloadbalancing:${var.aws_region}:${local.account_id}:listener/app/${var.project}-${each.key}/*/*",
      "arn:aws:elasticloadbalancing:${var.aws_region}:${local.account_id}:listener-rule/app/${var.project}-${each.key}/*/*/*",
      "arn:aws:elasticloadbalancing:${var.aws_region}:${local.account_id}:truststore/${var.project}-${each.key}-*/*",
    ]
  }

  statement {
    sid = "ManageEnvDnsRecords"
    actions = [
      "route53:GetHostedZone",
      "route53:ListResourceRecordSets",
      "route53:ChangeResourceRecordSets",
    ]
    resources = [aws_route53_zone.main.arn]
  }
}

data "aws_iam_policy_document" "env_data_iam" {
  for_each = local.env_role_names

  statement {
    sid = "ManageEnvRds"
    actions = [
      "rds:CreateDBSubnetGroup",
      "rds:ModifyDBSubnetGroup",
      "rds:DeleteDBSubnetGroup",
      "rds:CreateDBParameterGroup",
      "rds:ModifyDBParameterGroup",
      "rds:DeleteDBParameterGroup",
      "rds:ResetDBParameterGroup",
      "rds:CreateDBInstance",
      "rds:ModifyDBInstance",
      "rds:DeleteDBInstance",
      "rds:StartDBInstance",
      "rds:StopDBInstance",
      "rds:AddTagsToResource",
      "rds:RemoveTagsFromResource",
    ]
    resources = [
      "arn:aws:rds:${var.aws_region}:${local.account_id}:db:${var.project}-${each.key}",
      "arn:aws:rds:${var.aws_region}:${local.account_id}:subgrp:${var.project}-${each.key}",
      "arn:aws:rds:${var.aws_region}:${local.account_id}:pg:${var.project}-${each.key}-*",
      "arn:aws:rds:${var.aws_region}:${local.account_id}:og:default*",
      "arn:aws:rds:${var.aws_region}:${local.account_id}:snapshot:${var.project}-${each.key}-*",
    ]
  }

  # manage_master_user_password = true용 RDS 관리 시크릿 생명주기만 허용합니다(GetSecretValue 제외).
  statement {
    sid = "ManageRdsMasterSecretLifecycle"
    actions = [
      "secretsmanager:CreateSecret",
      "secretsmanager:DeleteSecret",
      "secretsmanager:DescribeSecret",
      "secretsmanager:RotateSecret",
      "secretsmanager:UpdateSecret",
      "secretsmanager:TagResource",
      "secretsmanager:PutResourcePolicy",
      "secretsmanager:DeleteResourcePolicy",
    ]
    resources = ["arn:aws:secretsmanager:${var.aws_region}:${local.account_id}:secret:rds!db-*"]
  }

  # EBS·RDS·Secrets Manager 기본 암호화 서비스 경유 호출만 허용합니다(직접 복호화 차단).
  statement {
    sid = "UseEncryptionViaAwsServices"
    actions = [
      "kms:CreateGrant",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
    ]
    resources = ["arn:aws:kms:${var.aws_region}:${local.account_id}:key/*"]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values = [
        "ec2.${var.aws_region}.amazonaws.com",
        "rds.${var.aws_region}.amazonaws.com",
        "secretsmanager.${var.aws_region}.amazonaws.com",
      ]
    }
  }

  statement {
    sid = "ManageEnvAlarms"
    actions = [
      "cloudwatch:PutMetricAlarm",
      "cloudwatch:DeleteAlarms",
      "cloudwatch:TagResource",
      "cloudwatch:UntagResource",
    ]
    resources = ["arn:aws:cloudwatch:${var.aws_region}:${local.account_id}:alarm:${var.project}-${each.key}-*"]
  }

  # INFRA-008의 앱·모니터링 EC2 인스턴스 역할과 프로필만 환경 접두사로 제한해 관리합니다.
  statement {
    sid = "ManageEnvInstanceRoles"
    actions = [
      "iam:CreateRole",
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy",
      "iam:GetRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:ListRolePolicies",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:ListRoleTags",
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:GetInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
    ]
    resources = [
      "arn:aws:iam::${local.account_id}:role/${var.project}-${each.key}-*",
      "arn:aws:iam::${local.account_id}:instance-profile/${var.project}-${each.key}-*",
    ]
  }

  # 관리형 정책은 SSM 접속용 AmazonSSMManagedInstanceCore만 연결할 수 있습니다.
  statement {
    sid       = "AttachSsmCorePolicyToEnvRoles"
    actions   = ["iam:AttachRolePolicy", "iam:DetachRolePolicy"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-${each.key}-*"]

    condition {
      test     = "ArnEquals"
      variable = "iam:PolicyARN"
      values   = ["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"]
    }
  }

  # EC2 서비스에 자기 환경의 인스턴스 역할만 전달할 수 있습니다.
  statement {
    sid       = "PassEnvInstanceRolesToEc2"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/${var.project}-${each.key}-*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ec2.amazonaws.com"]
    }
  }

  # 최초 환경 생성 시 AWS 서비스 연결 역할(ASG·ALB·RDS)이 없으면 자동 생성합니다.
  statement {
    sid     = "CreateAwsServiceLinkedRoles"
    actions = ["iam:CreateServiceLinkedRole"]
    resources = [
      "arn:aws:iam::${local.account_id}:role/aws-service-role/autoscaling.amazonaws.com/AWSServiceRoleForAutoScaling",
      "arn:aws:iam::${local.account_id}:role/aws-service-role/elasticloadbalancing.amazonaws.com/AWSServiceRoleForElasticLoadBalancing",
      "arn:aws:iam::${local.account_id}:role/aws-service-role/rds.amazonaws.com/AWSServiceRoleForRDS",
    ]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "autoscaling.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
        "rds.amazonaws.com",
      ]
    }
  }
}

resource "aws_iam_policy" "env_state_read" {
  for_each = local.env_role_names

  name        = "${var.project}-${each.value}-state-read"
  description = "Terraform state and describe permissions for ${each.key} stack"
  policy      = data.aws_iam_policy_document.env_state_read[each.key].json
}

resource "aws_iam_policy" "env_edge_compute" {
  for_each = local.env_role_names

  name        = "${var.project}-${each.value}-edge-compute"
  description = "NAT, ALB, DNS, EC2, and ASG permissions for ${each.key} stack"
  policy      = data.aws_iam_policy_document.env_edge_compute[each.key].json
}

resource "aws_iam_policy" "env_data_iam" {
  for_each = local.env_role_names

  name        = "${var.project}-${each.value}-data-iam"
  description = "RDS, CloudWatch alarms, and EC2 instance role permissions for ${each.key} stack"
  policy      = data.aws_iam_policy_document.env_data_iam[each.key].json
}

resource "aws_iam_role_policy_attachment" "env_state_read" {
  for_each = local.env_role_names

  role       = aws_iam_role.ci[each.value].name
  policy_arn = aws_iam_policy.env_state_read[each.key].arn
}

resource "aws_iam_role_policy_attachment" "env_edge_compute" {
  for_each = local.env_role_names

  role       = aws_iam_role.ci[each.value].name
  policy_arn = aws_iam_policy.env_edge_compute[each.key].arn
}

resource "aws_iam_role_policy_attachment" "env_data_iam" {
  for_each = local.env_role_names

  role       = aws_iam_role.ci[each.value].name
  policy_arn = aws_iam_policy.env_data_iam[each.key].arn
}

# ------------------------------------------------------------------------------
# 5. backend-deploy — ECR 푸시, 배포 번들 S3, 태그된 서버 SSM 배포, 다이제스트 기록
# ------------------------------------------------------------------------------
data "aws_iam_policy_document" "backend_deploy" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrPushBackendImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:DescribeImages",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [local.backend_ecr_arn]
  }

  statement {
    sid       = "ListDeployBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.deploy_bucket_arn]
  }

  statement {
    sid     = "ReadWriteDeployBundles"
    actions = ["s3:GetObject", "s3:PutObject"]
    resources = [
      "${local.deploy_bucket_arn}/dev/*",
      "${local.deploy_bucket_arn}/demo/*",
    ]
  }

  statement {
    sid = "DiscoverDeployTargets"
    actions = [
      "ec2:DescribeInstances",
      "ssm:DescribeInstanceInformation",
      "ssm:GetCommandInvocation",
    ]
    resources = ["*"]
  }

  # AWS 관리형 문서와 태그된 EC2 인스턴스 조건을 별도 statement로 분리해야 SendCommand가 통과합니다.
  statement {
    sid       = "SendCommandDocument"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ssm:${var.aws_region}::document/AWS-RunShellScript"]
  }

  statement {
    sid       = "SendCommandToTaggedServers"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:aws:ec2:${var.aws_region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Project"
      values   = [var.project]
    }

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Environment"
      values   = ["dev", "demo"]
    }

    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Role"
      values   = ["app", "monitoring"]
    }
  }

  statement {
    sid       = "RecordImageDigest"
    actions   = ["ssm:PutParameter"]
    resources = local.digest_param_arns
  }
}

resource "aws_iam_role_policy" "backend_deploy" {
  name   = "${var.project}-backend-deploy"
  role   = aws_iam_role.ci["backend-deploy"].id
  policy = data.aws_iam_policy_document.backend_deploy.json
}
