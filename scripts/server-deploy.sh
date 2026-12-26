#!/usr/bin/env bash
# EC2 안에서 새 버전을 띄워 확인하고, 실패하면 직전 버전으로 되돌립니다. (INFRA-010)
# 배포할 때는 ssm-deploy.sh가 이 파일을 서버로 보내 실행하고, 새 서버는 부팅할 때 인자 없는 deploy를 실행합니다.
#
#   server-deploy.sh deploy                       # 마지막으로 배포에 성공한 버전
#   server-deploy.sh deploy <버전> [sha256:...]   # 지정한 버전 (이미지 다이제스트는 app만)
#   server-deploy.sh rollback                     # 직전 버전
#
# 종료 코드: 0 성공, 10 실패했지만 기존 버전이 실행 중, 20 실패했고 복구하지 못함
#
# 이 출력은 공개 저장소의 Actions 로그에 남습니다. 컨테이너 로그와 환경 변수는 출력하지 않습니다.

set -euo pipefail

# 서버를 만들 때 Terraform이 적어 두는 값입니다(INFRA-008). 비밀값은 없습니다.
CONFIG_FILE="${KORUS_CONFIG_FILE:-/etc/korus/server.env}"
RELEASES="${KORUS_HOME:-/opt/korus}/releases"

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

die() { # <종료 코드> <메시지>
  log "[FAIL] $2"
  exit "$1"
}

# ------------------------------------------------------------------------------
# 준비: 실행 중인 컨테이너는 건드리지 않습니다.
# ------------------------------------------------------------------------------

# 비밀값은 파일로 저장하지 않고 환경 변수로만 docker compose에 넘깁니다.
load_parameters() {
  local prefix="/korus/${KORUS_ENV}" json name value
  if [[ "${KORUS_ROLE}" == "monitoring" ]]; then
    GRAFANA_ADMIN_PASSWORD="$(read_parameter "${prefix}/grafana_admin_password")" || return 1
    DISCORD_WEBHOOK_URL="$(read_parameter "${prefix}/discord_webhook_url")" || return 1
    export GRAFANA_ADMIN_PASSWORD DISCORD_WEBHOOK_URL
    export GRAFANA_ROOT_URL="https://monitor.${DOMAIN_NAME}/"
    return
  fi

  export CORS_ALLOW_ORIGINS="https://app.${DOMAIN_NAME}"
  # /korus/dev/app/clova_ocr_secret_key는 CLOVA_OCR_SECRET_KEY로 넘깁니다.
  json="$(aws ssm get-parameters-by-path --path "${prefix}/app" --with-decryption --output json)" || return 1
  while IFS= read -r name; do
    [[ -n "${name}" ]] || continue
    value="$(printf '%s' "${json}" | jq -r --arg name "${name}" '.Parameters[] | select(.Name == $name).Value')"
    name="$(basename "${name}" | tr '[:lower:]' '[:upper:]')"
    if [[ ! "${name}" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
      log "환경 변수로 쓸 수 없는 파라미터 이름입니다: ${name}"
      return 1
    fi
    export "${name}=${value}"
  done < <(printf '%s' "${json}" | jq -r '.Parameters[].Name')
}

read_parameter() { # <이름>
  aws ssm get-parameter --name "$1" --with-decryption --query Parameter.Value --output text
}

fetch_bundle() { # <릴리스> <버전> <다이제스트>
  local digest="$3"
  if [[ "${KORUS_ROLE}" == "app" ]]; then
    [[ -n "${digest}" ]] || digest="$(read_parameter "/korus/${KORUS_ENV}/backend_image_digest")" || return 1
    if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
      log "배포할 이미지가 없습니다. backend_image_digest 값: ${digest}"
      return 1
    fi
  fi
  mkdir -p "$1/bundle"
  echo "${digest}" >"$1/image_digest"
  aws s3 cp --only-show-errors "s3://${DEPLOY_BUCKET}/${KORUS_ENV}/${KORUS_ROLE}/$2.tar.gz" - |
    tar -xz --no-same-owner -C "$1/bundle"
}

compose() { # <릴리스> <docker compose 인자...>
  local release="$1"
  shift
  (
    # 파일이 여러 개면 번들의 .env에 있는 COMPOSE_FILE을 docker compose가 읽습니다.
    cd "${release}/bundle" || exit 1
    if [[ "${KORUS_ROLE}" == "app" ]]; then
      BACKEND_IMAGE="${BACKEND_REPOSITORY_URL}@$(<"${release}/image_digest")"
      export BACKEND_IMAGE
    fi
    docker compose "$@"
  )
}

# 필수 환경 변수가 없거나 상태를 확인할 서비스가 빠졌으면 여기서 멈춥니다.
check_bundle() { # <릴리스>
  local services service
  compose "$1" config --quiet || return 1
  services="$(compose "$1" config --services)" || return 1
  for service in "${SERVICES[@]}"; do
    if ! grep -qx "${service}" <<<"${services}"; then
      log "번들에 ${service} 서비스가 없습니다."
      return 1
    fi
  done
}

# 8GB 디스크가 차지 않게 쓰지 않는 이미지를 먼저 지웁니다. 지금 실행 중인 이미지는 롤백에 쓰므로 남습니다.
pull_images() { # <릴리스>
  local output
  docker image prune -af >/dev/null || return 1
  if [[ "${KORUS_ROLE}" == "app" ]]; then
    # 성공해도 암호 저장 경고가 나오므로 실패했을 때만 출력합니다. 로그인 정보는 끝날 때 지웁니다.
    if ! output="$(aws ecr get-login-password |
      docker login --username AWS --password-stdin "${BACKEND_REPOSITORY_URL%%/*}" 2>&1)"; then
      echo "${output}"
      return 1
    fi
  fi
  compose "$1" pull --quiet
}

# 앱이 1대일 때 잘못된 이미지로 바꾸면 롤백하는 동안 API가 멈춥니다.
# 그래서 새 이미지를 외부에 열지 않고 먼저 띄워 보고, 응답할 때만 교체합니다.
preflight() { # <릴리스>
  local name="korus-app-preflight" ip result=1
  [[ "${KORUS_ROLE}" == "app" && -n "${CURRENT}" ]] || return 0
  log "새 이미지를 따로 띄워 확인합니다."
  docker rm -f "${name}" >/dev/null 2>&1 || true
  if compose "$1" run -d --no-deps --name "${name}" app >/dev/null; then
    ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{println .IPAddress}}{{end}}' "${name}" | head -n 1)"
    for ((i = 0; i < HEALTH_ATTEMPTS; i++)); do
      if url_ok "http://${ip}:8000/health"; then
        result=0
        break
      fi
      sleep 5
    done
  fi
  docker rm -f "${name}" >/dev/null 2>&1 || true
  return "${result}"
}

# ------------------------------------------------------------------------------
# 교체와 확인
# ------------------------------------------------------------------------------
start() { # <릴리스>
  # Alloy는 종료에 10초쯤 걸립니다. 한꺼번에 교체하면 그동안 API도 멈추므로 앱부터 교체합니다.
  if [[ "${KORUS_ROLE}" == "app" ]]; then
    compose "$1" up -d --quiet-pull --no-deps "${UP_ARGS[@]}" app || return 1
  fi
  compose "$1" up -d --quiet-pull --remove-orphans "${UP_ARGS[@]}"
}

url_ok() { curl -fsS --max-time 3 -o /dev/null "$1" 2>/dev/null; }

# 모든 컨테이너가 실행 중일 때만 상태를 출력합니다. 재시작 횟수가 들어 있어 반복 재시작도 드러납니다.
container_state() { # <릴리스>
  local ids state
  ids="$(compose "$1" ps -aq)" || return 1
  [[ -n "${ids}" ]] || return 1
  # shellcheck disable=SC2086 # ID마다 인자를 나눕니다.
  state="$(docker inspect --format '{{.Id}} {{.State.Status}} {{.RestartCount}}' ${ids})" || return 1
  if grep -qv ' running ' <<<"${state}"; then return 1; fi
  echo "${state}"
}

# 재시작 없이 5초 간격으로 3번 연속 정상이어야 통과합니다.
verify() { # <릴리스>
  local passes=0 previous="" state url
  for ((i = 0; i < HEALTH_ATTEMPTS; i++)); do
    if state="$(container_state "$1")"; then
      for url in "${HEALTH_URLS[@]}"; do
        url_ok "${url}" || state=""
      done
    else
      state=""
    fi

    if [[ -z "${state}" ]]; then
      passes=0
    elif [[ "${state}" == "${previous}" ]]; then
      passes=$((passes + 1))
    else
      passes=1
    fi
    if ((passes == 3)); then return 0; fi
    previous="${state}"
    sleep 5
  done
  return 1
}

use_release() { # <릴리스>: 기록을 바꾸고 직전 릴리스만 남깁니다.
  local old
  if [[ -n "${CURRENT}" ]]; then ln -sfn "${CURRENT}" "${RELEASES}/previous"; fi
  ln -sfn "$1" "${RELEASES}/current"
  for old in "${RELEASES}"/2*; do
    if [[ "${old}" != "$1" && "${old}" != "${CURRENT}" ]]; then rm -rf "${old}"; fi
  done
}

deploy() { # <버전> <다이제스트>
  local release
  release="${RELEASES}/$(date -u +%Y%m%dT%H%M%SZ)-$$"
  log "${KORUS_ENV} ${KORUS_ROLE} 배포를 시작합니다: $1 $2"

  if ! { fetch_bundle "${release}" "$1" "$2" && check_bundle "${release}" &&
    pull_images "${release}" && preflight "${release}"; }; then
    rm -rf "${release}"
    if [[ -n "${CURRENT}" ]]; then die 10 "새 버전을 준비하지 못해 교체하지 않았습니다. 기존 버전은 그대로 실행 중입니다."; fi
    die 20 "새 버전을 준비하지 못했습니다. 실행 중인 버전이 없습니다."
  fi

  if start "${release}" && verify "${release}"; then
    use_release "${release}"
    log "[OK] 배포했습니다."
    return
  fi

  if [[ -z "${CURRENT}" ]]; then die 20 "새 버전이 정상으로 뜨지 않았습니다. 되돌릴 이전 버전이 없습니다."; fi
  log "새 버전이 정상으로 뜨지 않아 이전 버전으로 되돌립니다."
  if start "${CURRENT}" && verify "${CURRENT}"; then
    rm -rf "${release}"
    die 10 "새 버전은 실패했고 이전 버전으로 되돌렸습니다."
  fi
  die 20 "이전 버전으로도 되돌리지 못했습니다. Session Manager로 접속해 docker ps를 확인하세요."
}

rollback() {
  local previous
  previous="$(readlink "${RELEASES}/previous" || true)"
  [[ -n "${previous}" ]] || die 10 "되돌릴 이전 버전이 없습니다."
  log "${KORUS_ENV} ${KORUS_ROLE}을 직전 버전으로 되돌립니다."
  if start "${previous}" && verify "${previous}"; then
    ln -sfn "${previous}" "${RELEASES}/current"
    rm -f "${RELEASES}/previous"
    log "[OK] 되돌렸습니다."
    return
  fi
  die 20 "직전 버전의 상태 확인에 실패했습니다. Session Manager로 접속해 docker ps를 확인하세요."
}

# ------------------------------------------------------------------------------
# 실행
# ------------------------------------------------------------------------------
set -a
# shellcheck source=/dev/null
source "${CONFIG_FILE}"
set +a
export AWS_DEFAULT_REGION="${AWS_REGION}"
export COMPOSE_PROJECT_NAME="korus-${KORUS_ROLE}"
export COMPOSE_PROGRESS=quiet

case "${KORUS_ROLE}" in
  app)
    SERVICES=(app alloy)
    HEALTH_URLS=(http://127.0.0.1:8000/health)
    HEALTH_ATTEMPTS=12
    # 바뀐 컨테이너만 다시 만듭니다. --no-build는 서버에서 이미지를 만들지 못하게 막습니다.
    UP_ARGS=(--no-build)
    ;;
  monitoring)
    SERVICES=(prometheus grafana loki)
    HEALTH_URLS=(http://127.0.0.1:9090/-/healthy http://127.0.0.1:3000/api/health http://127.0.0.1:3100/ready)
    HEALTH_ATTEMPTS=36
    # 설정 파일의 내용만 바뀌어도 반영되게 합니다.
    UP_ARGS=(--no-build --force-recreate)
    ;;
  *) die 20 "KORUS_ROLE은 app 또는 monitoring이어야 합니다." ;;
esac

mkdir -p "${RELEASES}"
# 부팅 중 배포와 Actions의 배포가 겹치면 먼저 시작한 쪽이 끝나기를 기다립니다.
exec 9>"${RELEASES}/.lock"
flock -w 300 9 || die 10 "다른 배포가 5분 넘게 끝나지 않았습니다."

CURRENT="$(readlink "${RELEASES}/current" || true)"

# ECR 로그인 정보를 서버에 남기지 않습니다.
DOCKER_CONFIG="$(mktemp -d)"
export DOCKER_CONFIG
trap 'rm -rf "${DOCKER_CONFIG}"' EXIT

if ! load_parameters; then
  die "$([[ -n "${CURRENT}" ]] && echo 10 || echo 20)" "Parameter Store에서 설정을 읽지 못했습니다."
fi

case "${1:-}" in
  deploy) deploy "${2:-current}" "${3:-}" ;;
  rollback) rollback ;;
  *) die 10 "usage: $0 deploy [버전] [sha256:...] | rollback" ;;
esac
