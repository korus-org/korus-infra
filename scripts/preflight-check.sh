#!/usr/bin/env bash
# KORUS 인프라 배포 전 사전 점검 스크립트 (INFRA-001)
# - 필수 CLI 도구(terraform >= 1.10, aws, gh) 확인
# - AWS 계정 자격 증명 및 조직 정책(SCP) 허용 리전 확인 (ap-northeast-2 우선, 차단 시 ap-southeast-2 대안 점검)
# - 가용 영역(>= 2개), EC2 t3.micro(앱)·t3.small(모니터링) 제공 AZ, RDS PostgreSQL 16 엔진 버전 확인
# - GitHub OIDC Provider 기존 존재 여부, Route 53 호스팅 영역, AWS Budgets API 권한 확인
#
# 사용법:
#   ./scripts/preflight-check.sh [--region <aws-region>]

set -euo pipefail

TARGET_REGION="${AWS_REGION:-}"
FALLBACK_REGION="ap-southeast-2"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)
      TARGET_REGION="${2:-}"
      shift 2
      ;;
    -h|--help)
      echo "usage: $0 [--region <aws-region>]"
      exit 0
      ;;
    *)
      echo "알 수 없는 옵션: $1" >&2
      exit 1
      ;;
  esac
done

echo "==> [1/6] 필수 CLI 도구 확인"
for cmd in terraform aws gh; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "  [FAIL] '${cmd}' 명령어를 찾을 수 없습니다." >&2
    exit 1
  fi
done

TF_VER_RAW="$(terraform version | head -n 1)"
TF_VER_NUM="$(echo "${TF_VER_RAW}" | sed -E 's/.*v([0-9]+\.[0-9]+).*/\1/')"
TF_MAJOR="${TF_VER_NUM%%.*}"
TF_MINOR="${TF_VER_NUM##*.}"
if (( TF_MAJOR < 1 || (TF_MAJOR == 1 && TF_MINOR < 10) )); then
  echo "  [FAIL] S3 네이티브 잠금(use_lockfile = true)을 위해 Terraform 1.10 이상이 필요합니다. (현재: ${TF_VER_RAW})" >&2
  exit 1
fi
echo "  [OK] ${TF_VER_RAW}"
echo "  [OK] $(aws --version 2>&1 | head -n 1)"
echo "  [OK] $(gh --version | head -n 1)"

echo ""
echo "==> [2/6] AWS 자격 증명 확인"
ACCOUNT_ID="$(aws sts get-caller-identity --query 'Account' --output text)"
CALLER_ARN="$(aws sts get-caller-identity --query 'Arn' --output text)"
echo "  [OK] Account ID : ${ACCOUNT_ID}"
echo "  [OK] Caller ARN : ${CALLER_ARN}"

echo ""
echo "==> [3/6] 리전 조직 정책(SCP) 및 가용 영역 · t3.micro / t3.small 제공 확인"
ACTIVE_REGION=""
CANDIDATE_REGIONS=()
if [[ -n "${TARGET_REGION}" ]]; then
  CANDIDATE_REGIONS=("${TARGET_REGION}")
else
  CANDIDATE_REGIONS=("ap-northeast-2" "${FALLBACK_REGION}")
fi

for reg in "${CANDIDATE_REGIONS[@]}"; do
  if AZ_LIST="$(aws ec2 describe-availability-zones \
    --region "${reg}" \
    --filters Name=state,Values=available \
    --query 'AvailabilityZones[].ZoneName' \
    --output text 2>/dev/null)"; then
    ACTIVE_REGION="${reg}"
    break
  else
    echo "  [WARN] 리전 '${reg}' 접근 불가 (조직 SCP 제한 또는 권한 부족)"
  fi
done

if [[ -z "${ACTIVE_REGION}" ]]; then
  echo "  [FAIL] 후보 리전(${CANDIDATE_REGIONS[*]})에서 EC2 가용 영역을 조회할 수 없습니다." >&2
  exit 1
fi

read -r -a AZ_ARR <<<"${AZ_LIST}"
if (( ${#AZ_ARR[@]} < 2 )); then
  echo "  [FAIL] ALB 구성을 위해 최소 2개 가용 영역이 필요합니다. (${ACTIVE_REGION}: ${AZ_LIST})" >&2
  exit 1
fi
echo "  [OK] 선택된 활성 리전 : ${ACTIVE_REGION} (가용 영역 ${#AZ_ARR[@]}개: ${AZ_LIST})"

for itype in t3.micro t3.small; do
  ITYPE_AZS="$(aws ec2 describe-instance-type-offerings \
    --region "${ACTIVE_REGION}" \
    --location-type availability-zone \
    --filters Name=instance-type,Values="${itype}" \
    --query 'InstanceTypeOfferings[].Location' \
    --output text)"
  read -r -a ITYPE_ARR <<<"${ITYPE_AZS}"
  if (( ${#ITYPE_ARR[@]} < 2 )); then
    echo "  [FAIL] ${ACTIVE_REGION}에서 ${itype}를 제공하는 AZ가 2개 미만입니다: ${ITYPE_AZS}" >&2
    exit 1
  fi
  echo "  [OK] ${itype} 제공 AZ : ${ITYPE_AZS}"
done

echo ""
echo "==> [4/6] RDS PostgreSQL 16 엔진 지원 버전 확인 (${ACTIVE_REGION})"
PG_VER="$(aws rds describe-db-engine-versions \
  --region "${ACTIVE_REGION}" \
  --engine postgres \
  --engine-version 16 \
  --query 'DBEngineVersions[-1].EngineVersion' \
  --output text)"
if [[ -z "${PG_VER}" || "${PG_VER}" == "None" ]]; then
  echo "  [FAIL] ${ACTIVE_REGION}에서 RDS PostgreSQL 16 버전을 조회하지 못했습니다." >&2
  exit 1
fi
echo "  [OK] RDS PostgreSQL 16 최신 조회 버전 : ${PG_VER} (pgvector 확장 지원 계열)"

echo ""
echo "==> [5/6] GitHub OIDC Provider 및 Route 53 도메인 상태 확인"
OIDC_ARNS="$(aws iam list-open-id-connect-providers --query 'OpenIDConnectProviderList[].Arn' --output text)"
GITHUB_OIDC_FOUND="false"
for arn in ${OIDC_ARNS}; do
  if [[ "${arn}" == *"token.actions.githubusercontent.com"* ]]; then
    GITHUB_OIDC_FOUND="true"
    echo "  [INFO] 기존 GitHub OIDC Provider 존재 : ${arn}"
    echo "         -> bootstrap 적용 시 create_github_oidc_provider = false 를 사용하세요."
  fi
done
if [[ "${GITHUB_OIDC_FOUND}" == "false" ]]; then
  echo "  [OK] 기존 GitHub OIDC Provider 없음 -> bootstrap에서 새로 생성 가능 (create_github_oidc_provider = true)"
fi

HZ_LIST="$(aws route53 list-hosted-zones --query 'HostedZones[].[Name,Id]' --output text)"
if [[ -z "${HZ_LIST}" ]]; then
  echo "  [INFO] 현재 등록된 Route 53 Hosted Zone 없음 (INFRA-004 착수 전 커스텀 도메인 준비 필요)"
else
  echo "  [OK] 기존 Route 53 Hosted Zones:"
  echo "${HZ_LIST}" | sed 's/^/       - /'
fi

echo ""
echo "==> [6/6] AWS Budgets API 권한 확인"
if BUDGET_COUNT="$(aws budgets describe-budgets --account-id "${ACCOUNT_ID}" --query 'length(Budgets || `[]`)' --output text 2>/dev/null)"; then
  echo "  [OK] Budgets API 조회 성공 (현재 등록된 예산 수: ${BUDGET_COUNT}개)"
else
  echo "  [WARN] Budgets API 조회 실패 — bootstrap 예산 리소스 생성 권한을 확인하세요."
fi

echo ""
echo "==> 사전 점검 완료 (권장 리전 변수: aws_region = \"${ACTIVE_REGION}\")"
