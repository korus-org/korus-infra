#!/usr/bin/env bash
# EC2 태그로 서버를 찾아 SSM으로 한 대씩 배포하고, 실패하면 모두 직전 버전으로 되돌립니다. (INFRA-010)
# korus-backend의 배포 워크플로가 이미지와 번들을 올린 뒤 실행합니다. aws와 jq가 필요합니다.
#
#   export AWS_REGION=ap-southeast-2 DEPLOY_BUCKET=<배포 버킷>
#   ./scripts/ssm-deploy.sh app dev <버전> sha256:<이미지 다이제스트>
#   ./scripts/ssm-deploy.sh monitoring dev <버전>
#
# 번들은 s3://<배포 버킷>/<dev|demo>/<app|monitoring>/<버전>.tar.gz에 미리 올려 둡니다.
# 앱과 모니터링은 따로 실행하므로 모니터링 배포가 실패해도 앱은 그대로입니다.

set -euo pipefail

usage() {
  echo "usage: $0 app <dev|demo> <버전> <sha256:...> | monitoring <dev|demo> <버전>" >&2
  exit 2
}

ROLE="${1:-}"
ENVIRONMENT="${2:-}"
VERSION="${3:-}"
DIGEST="${4:-}"

# 아래 값은 서버에서 root로 실행할 명령에 들어가므로 형식을 엄격히 확인합니다.
[[ "${ROLE}" =~ ^(app|monitoring)$ && "${ENVIRONMENT}" =~ ^(dev|demo)$ ]] || usage
[[ "${VERSION}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ && "${VERSION}" != "current" ]] || usage
if [[ "${ROLE}" == "app" ]]; then
  [[ "${DIGEST}" =~ ^sha256:[0-9a-f]{64}$ ]] || usage
else
  [[ -z "${DIGEST}" ]] || usage
fi
: "${DEPLOY_BUCKET:?DEPLOY_BUCKET 환경 변수가 필요합니다}"
export AWS_DEFAULT_REGION="${AWS_REGION:?AWS_REGION 환경 변수가 필요합니다}"

BUNDLES="s3://${DEPLOY_BUCKET}/${ENVIRONMENT}/${ROLE}"
SERVER_SCRIPT="$(dirname "$0")/server-deploy.sh"
UPDATED=" " # 배포에 성공한 서버 ID. 앞뒤 공백으로 구분합니다.

fail() {
  echo "::error::$1"
  exit 1
}

# 아직 배포하지 않은 서버 하나를 고릅니다. 배포 중에 ASG가 새로 만든 서버도 여기서 찾습니다.
next_server() {
  local ids id
  ids="$(aws ec2 describe-instances \
    --filters "Name=tag:Project,Values=korus" \
    "Name=tag:Environment,Values=${ENVIRONMENT}" \
    "Name=tag:Role,Values=${ROLE}" \
    "Name=instance-state-name,Values=running" \
    --query 'Reservations[].Instances[].InstanceId' --output text)" || return 1
  for id in ${ids}; do
    if [[ "${UPDATED}" != *" ${id} "* ]]; then
      echo "${id}"
      return
    fi
  done
}

# 막 켜진 서버는 SSM 에이전트가 연결될 때까지 기다립니다(최대 5분).
wait_online() { # <서버>
  local status
  for ((i = 0; i < 30; i++)); do
    status="$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$1" \
      --query 'InstanceInformationList[0].PingStatus' --output text)" || return 1
    if [[ "${status}" == "Online" ]]; then return 0; fi
    sleep 10
  done
  echo "$1: SSM에 연결되지 않습니다."
  return 1
}

# 서버에서 server-deploy.sh를 실행합니다. 서버 스크립트의 종료 코드(0, 10, 20)를 그대로 돌려줍니다.
run_on_server() { # <서버> <server-deploy.sh 인자>
  local parameters command_id result status code
  echo "::group::$1 $2"
  wait_online "$1" || { echo "::endgroup::"; return 20; }

  # 스크립트의 {{ }}를 SSM이 자기 변수로 읽지 않도록 base64로 보냅니다.
  # 부팅 스크립트가 Docker를 설치하는 중이면 끝날 때까지 기다립니다.
  parameters="$(jq -n --arg script "$(base64 <"${SERVER_SCRIPT}" | tr -d '\n')" --arg args "$2" '{
    executionTimeout: ["1200"],
    commands: [
      "cloud-init status --wait >/dev/null 2>&1 || true",
      "file=$(mktemp)",
      "echo \($script) | base64 -d >\"$file\"",
      "bash \"$file\" \($args)",
      "code=$?",
      "rm -f \"$file\"",
      "exit $code"
    ]
  }')"
  command_id="$(aws ssm send-command --instance-ids "$1" --document-name AWS-RunShellScript \
    --comment "korus ${ENVIRONMENT} ${ROLE} ${VERSION:0:50}" --timeout-seconds 60 \
    --parameters "${parameters}" --query Command.CommandId --output text)" || { echo "::endgroup::"; return 20; }

  # aws ssm wait는 100초 뒤에 포기하므로 직접 확인합니다.
  status="Pending"
  for ((i = 0; i < 270; i++)); do
    sleep 5
    if ! result="$(aws ssm get-command-invocation --command-id "${command_id}" --instance-id "$1" --output json 2>&1)"; then
      # 보낸 직후에는 아직 조회되지 않을 수 있습니다.
      if [[ "${result}" == *InvocationDoesNotExist* ]]; then continue; fi
      echo "${result}"
      break
    fi
    status="$(jq -r .Status <<<"${result}")"
    if [[ ! "${status}" =~ ^(Pending|InProgress|Delayed|Cancelling)$ ]]; then break; fi
  done

  code=20
  if jq -e . >/dev/null 2>&1 <<<"${result}"; then
    jq -r '.StandardOutputContent, .StandardErrorContent | select(. != "")' <<<"${result}"
    if [[ "${status}" == "Success" ]]; then
      code=0
    elif [[ "$(jq -r .ResponseCode <<<"${result}")" == "10" ]]; then
      code=10
    fi
  fi
  echo "SSM 결과: ${status}"
  echo "::endgroup::"
  return "${code}"
}

# 남은 서버가 없을 때까지 한 대씩 배포합니다. 실패하면 바로 멈춥니다.
deploy_pending() {
  local id
  while true; do
    id="$(next_server)" || fail "서버 목록을 조회하지 못했습니다."
    [[ -n "${id}" ]] || return 0
    CODE=0
    run_on_server "${id}" "deploy ${VERSION} ${DIGEST}" || CODE=$?
    FAILED="${id}"
    if ((CODE != 0)); then return 1; fi
    UPDATED+="${id} "
  done
}

# 새 서버는 부팅할 때 여기 기록된 버전으로 시작합니다.
record() {
  aws s3 cp --only-show-errors "${BUNDLES}/${VERSION}.tar.gz" "${BUNDLES}/current.tar.gz" ||
    fail "번들을 현재 버전으로 기록하지 못했습니다."
  if [[ "${ROLE}" == "app" ]]; then
    aws ssm put-parameter --name "/korus/${ENVIRONMENT}/backend_image_digest" \
      --type String --value "${DIGEST}" --overwrite >/dev/null || fail "이미지 다이제스트를 기록하지 못했습니다."
  fi
}

if ! deploy_pending; then
  for id in ${UPDATED}; do
    run_on_server "${id}" rollback || echo "::error::${id}를 직전 버전으로 되돌리지 못했습니다."
  done
  if ((CODE == 10)); then fail "${FAILED} 배포에 실패해 기존 버전을 유지합니다."; fi
  fail "${FAILED} 배포에 실패했고 복구하지 못했습니다. Session Manager로 접속해 확인하세요."
fi

record

if [[ "${UPDATED}" == " " ]]; then
  # dev는 매일 지우므로 서버가 없는 때에도 병합될 수 있습니다.
  echo "::warning::켜진 ${ROLE} 서버가 없어 버전만 기록했습니다. 다음에 만드는 서버가 이 버전으로 시작합니다."
  exit 0
fi

# 기록하기 전에 부팅한 서버는 이전 버전으로 시작했으므로 한 번 더 확인합니다.
deploy_pending || fail "새 버전을 기록했지만 새로 켜진 ${FAILED}의 배포에 실패했습니다."

echo "[OK] ${ENVIRONMENT} ${ROLE} ${VERSION} 배포 완료:${UPDATED}"
