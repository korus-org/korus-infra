#!/usr/bin/env bash
# ssm-deploy.sh와 server-deploy.sh의 순서와 롤백을 가짜 aws·docker로 확인합니다. AWS와 Docker가 필요 없습니다.
#   ./scripts/tests/deploy-test.sh

set -euo pipefail

SCRIPTS="$(cd "$(dirname "$0")/.." && pwd)"
export SCRIPTS PATH="${SCRIPTS}/tests/stubs:${PATH}"
D1="sha256:$(printf '1%.0s' {1..64})"
D2="sha256:$(printf '2%.0s' {1..64})"
FAILURES=0

ROOT="$(mktemp -d)"
trap 'rm -rf "${ROOT}"' EXIT

begin() { # <이름>: 빈 폴더에서 시작합니다.
  NAME="$1"
  export T="${ROOT}/${RANDOM}${RANDOM}"
  mkdir -p "${T}/fail" "${T}/params"
  touch "${T}/calls" "${T}/servers"
}

check() { # <설명> <기대값> <실제값>
  if [[ "$2" == "$3" ]]; then
    echo "ok   ${NAME}: $1"
  else
    echo "FAIL ${NAME}: $1"
    diff <(echo "$2") <(echo "$3") | sed 's/^/       /' || true
    FAILURES=$((FAILURES + 1))
  fi
}

run() { # <명령...>: 종료 코드는 CODE, 출력은 $T/output
  CODE=0
  "$@" >"${T}/output" 2>&1 || CODE=$?
}

calls() { cat "${T}/calls"; }

# ------------------------------------------------------------------------------
# ssm-deploy.sh
# ------------------------------------------------------------------------------
export AWS_REGION=ap-southeast-2 DEPLOY_BUCKET=test-bucket
APP_RECORD="record s3://test-bucket/dev/app/v2.tar.gz s3://test-bucket/dev/app/current.tar.gz
record /korus/dev/backend_image_digest ${D2}"

begin "앱 2대 배포"
echo "i-1 i-2" >"${T}/servers"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "종료 코드" 0 "${CODE}"
check "한 대씩 배포한 뒤 기록" "i-1 deploy v2 ${D2}
i-2 deploy v2 ${D2}
${APP_RECORD}" "$(calls)"

begin "두 번째 서버 실패"
echo "i-1 i-2 i-3" >"${T}/servers"
echo 10 >"${T}/fail/i-2"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "종료 코드" 1 "${CODE}"
check "첫 서버를 되돌리고 기록하지 않음" "i-1 deploy v2 ${D2}
i-2 deploy v2 ${D2}
i-1 rollback" "$(calls)"
check "기존 버전 유지 안내" 1 "$(grep -c '기존 버전을 유지' "${T}/output")"

begin "복구 실패"
echo "i-1" >"${T}/servers"
echo 20 >"${T}/fail/i-1"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "종료 코드" 1 "${CODE}"
check "직접 확인하라는 안내" 1 "$(grep -c 'Session Manager' "${T}/output")"

begin "켜진 서버 없음"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "종료 코드" 0 "${CODE}"
check "버전만 기록" "${APP_RECORD}" "$(calls)"

begin "배포 중 서버 증가"
echo "i-1" >"${T}/servers"
echo "i-1 i-9" >"${T}/scale_out"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "새 서버에도 배포" "i-9 deploy v2 ${D2}" "$(calls | grep i-9)"

begin "버전을 기록하는 사이 서버 증가"
echo "i-1" >"${T}/servers"
echo "i-1 i-9" >"${T}/scale_out_late"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "이전 버전으로 부팅했을 새 서버에도 배포" "i-1 deploy v2 ${D2}
${APP_RECORD}
i-9 deploy v2 ${D2}" "$(calls)"

begin "서버 조회 실패"
touch "${T}/fail/describe"
run "${SCRIPTS}/ssm-deploy.sh" app dev v2 "${D2}"
check "종료 코드" 1 "${CODE}"
check "서버가 없다고 보고 기록하지 않음" "" "$(calls)"

begin "모니터링 배포"
echo "i-5" >"${T}/servers"
run "${SCRIPTS}/ssm-deploy.sh" monitoring demo v2
check "이미지 다이제스트는 기록하지 않음" "i-5 deploy v2
record s3://test-bucket/demo/monitoring/v2.tar.gz s3://test-bucket/demo/monitoring/current.tar.gz" \
  "$(calls | sed 's/ *$//')"

begin "잘못된 인자"
while IFS='|' read -r -a arguments; do
  run "${SCRIPTS}/ssm-deploy.sh" "${arguments[@]}"
  check "거부: ${arguments[*]}" 2 "${CODE}"
done <<ARGS
app|dev|v2
app|prod|v2|${D2}
app|dev|v2;reboot|${D2}
app|dev|../v2|${D2}
app|dev|current|${D2}
app|dev|v2|latest
monitoring|dev|v2|${D2}
ARGS
check "AWS를 호출하지 않음" "" "$(calls)"

# ------------------------------------------------------------------------------
# server-deploy.sh
# ------------------------------------------------------------------------------
bundle() { # <역할> <버전> <서비스...>
  local role="$1" version="$2" dir="${T}/bundle"
  shift 2
  mkdir -p "${dir}" "${T}/bundles/dev/${role}"
  echo "${version}" >"${dir}/version"
  printf '%s\n' "$@" >"${dir}/services"
  tar -czf "${T}/bundles/dev/${role}/${version}.tar.gz" -C "${dir}" .
}

server() { # <역할>
  export KORUS_CONFIG_FILE="${T}/server.env" KORUS_HOME="${T}/home"
  cat >"${KORUS_CONFIG_FILE}" <<ENV
KORUS_ENV=dev
KORUS_ROLE=$1
AWS_REGION=ap-southeast-2
DOMAIN_NAME=example.com
DEPLOY_BUCKET=test-bucket
BACKEND_REPOSITORY_URL=registry.example.com/korus-backend
ENV
  mkdir -p "${T}/params/korus/dev/app"
  printf 'secret-ocr' >"${T}/params/korus/dev/app/clova_ocr_secret_key"
  printf 'secret-grafana' >"${T}/params/korus/dev/grafana_admin_password"
  printf 'secret-webhook' >"${T}/params/korus/dev/discord_webhook_url"
}

running() { cat "${KORUS_HOME}/releases/current/bundle/version"; }
deploy_server() { run "${SCRIPTS}/server-deploy.sh" deploy "$@"; }

app_v1() { # v1이 실행 중인 앱 서버
  server app
  bundle app v1 app alloy
  bundle app v2 app alloy
  deploy_server v1 "${D1}"
  : >"${T}/calls"
}

begin "앱 서버"
app_v1
check "첫 배포" "0 v1" "${CODE} $(running)"
deploy_server v2 "${D2}"
check "종료 코드" 0 "${CODE}"
check "먼저 띄워 보고, 앱부터 교체" "pull v2
preflight v2
up app v2 registry.example.com/korus-backend@${D2}
up all v2 registry.example.com/korus-backend@${D2}" "$(calls)"
check "비밀값과 주소를 환경 변수로 전달" "CLOVA_OCR_SECRET_KEY=secret-ocr
CORS_ALLOW_ORIGINS=https://app.example.com" "$(grep -E '^(CLOVA|CORS)' "${T}/env" | sort)"
check "출력과 배포 폴더에 비밀값 없음" "" "$(grep -rl secret- "${T}/output" "${KORUS_HOME}" || true)"
run "${SCRIPTS}/server-deploy.sh" rollback
check "직전 버전으로 되돌리기" "0 v1" "${CODE} $(running)"
check "직전 이미지 사용" "up all v1 registry.example.com/korus-backend@${D1}" "$(calls | tail -n 1)"

begin "새 서버 부팅"
server app
bundle app v2 app alloy
cp "${T}/bundles/dev/app/v2.tar.gz" "${T}/bundles/dev/app/current.tar.gz"
printf '%s' "${D2}" >"${T}/params/korus/dev/backend_image_digest"
deploy_server
check "기록된 버전으로 시작" "0 v2" "${CODE} $(running)"
printf 'not-deployed' >"${T}/params/korus/dev/backend_image_digest"
rm -rf "${KORUS_HOME}"
deploy_server
check "기록된 버전이 없으면 실패" 20 "${CODE}"

begin "응답하지 않는 새 이미지"
app_v1
echo v2 >"${T}/bad_image"
deploy_server v2 "${D2}"
check "기존 컨테이너를 교체하지 않음" "10 v1 0" "${CODE} $(running) $(calls | grep -c '^up' || true)"

begin "교체한 뒤 반복 재시작"
app_v1
echo v2 >"${T}/broken"
deploy_server v2 "${D2}"
check "이전 버전으로 복구" "10 v1" "${CODE} $(running)"
check "v2 다음에 v1을 다시 실행" "all v2 all v1" "$(calls | grep '^up all' | cut -d' ' -f2,3 | xargs)"

begin "이전 버전도 실패"
app_v1
printf 'v1\nv2\n' >"${T}/broken"
deploy_server v2 "${D2}"
check "복구 실패를 구분" 20 "${CODE}"

begin "서비스가 빠진 번들"
app_v1
bundle app v3 app
deploy_server v3 "${D2}"
check "교체하지 않음" "10 v1 " "${CODE} $(running) $(calls)"

begin "모니터링 서버"
server monitoring
bundle monitoring v1 prometheus grafana loki
bundle monitoring v2 prometheus grafana loki
deploy_server v1
check "첫 배포" "0 v1" "${CODE} $(running)"
check "비밀값과 주소를 환경 변수로 전달" "DISCORD_WEBHOOK_URL=secret-webhook
GRAFANA_ADMIN_PASSWORD=secret-grafana
GRAFANA_ROOT_URL=https://monitor.example.com/" "$(grep -E '^(DISCORD|GRAFANA)' "${T}/env" | sort)"
check "앱 비밀값은 읽지 않음" "" "$(grep CLOVA "${T}/env" || true)"
rm "${T}/params/korus/dev/discord_webhook_url"
: >"${T}/calls"
deploy_server v2
check "웹훅 주소가 없으면 교체하지 않음" "10 v1 " "${CODE} $(running) $(calls)"

if ((FAILURES > 0)); then
  echo "${FAILURES}개 실패"
  exit 1
fi
echo "모두 통과"
