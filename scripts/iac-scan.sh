#!/usr/bin/env bash
# Terraform 코드를 TFLint(잘못된 값)와 Trivy(위험한 보안 설정)로 검사합니다. (INFRA-005)
# CI와 로컬이 이 스크립트를 함께 씁니다. Docker만 있으면 되고 AWS에는 접속하지 않습니다.
#
# 사용법:
#   ./scripts/iac-scan.sh           # 둘 다
#   ./scripts/iac-scan.sh tflint
#   ./scripts/iac-scan.sh trivy

set -euo pipefail

# 태그는 다른 이미지를 가리키도록 바뀔 수 있어 digest로 고정합니다. 올릴 때는 버전과 digest를 함께 바꿉니다.
TFLINT_IMAGE="ghcr.io/terraform-linters/tflint:v0.66.0@sha256:65b9944a9274c4989492c1d79998c2801664bf8a55fddb4bd3a9e6d73a006ddc"
TRIVY_IMAGE="ghcr.io/aquasecurity/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36"

cd "$(dirname "$0")/.."

# 저장소는 읽기 전용으로 연결합니다.
# count = 0으로 꺼 둔 리소스는 검사되지 않으므로 RDS와 워커용 mTLS를 켠 상태로 검사합니다.
run_in_docker() {
  docker run --rm -v "$PWD:/data:ro" -w /data -e TF_VAR_enable_rds=true -e TF_VAR_enable_worker_mtls=true "$@"
}

run_tflint() {
  echo "==> TFLint"
  # GITHUB_TOKEN은 있을 때만 넘깁니다. 플러그인을 받을 때 GitHub API 호출 제한을 늘립니다.
  run_in_docker -e GITHUB_TOKEN --entrypoint /bin/sh "${TFLINT_IMAGE}" -c \
    'tflint --init --config=/data/.tflint.hcl && tflint --recursive --config=/data/.tflint.hcl --format=compact'
}

run_trivy() {
  echo "==> Trivy IaC"
  # HIGH 이상이 있으면 실패합니다. 예외는 해당 리소스 위에 이유와 함께 `#trivy:ignore:<ID>`를 적습니다.
  run_in_docker "${TRIVY_IMAGE}" config --severity HIGH,CRITICAL --exit-code 1 .
}

case "${1:-all}" in
  tflint) run_tflint ;;
  trivy) run_trivy ;;
  all)
    run_tflint
    run_trivy
    ;;
  *)
    echo "usage: $0 [tflint|trivy]" >&2
    exit 1
    ;;
esac
