#!/usr/bin/env bash
# 이슈 템플릿과 자동 라벨(.github/scripts/label-by-title.js)이 사용하는 라벨을 레포에 생성합니다. (이미 있으면 색상/설명만 갱신)
# 이슈 폼은 레포에 없는 라벨을 자동으로 붙이지 못하므로, 레포를 만든 직후 한 번 실행하세요.
#
# 사용법: ./scripts/setup-labels.sh <owner>/<repo> [<owner>/<repo> ...]
#   예)   ./scripts/setup-labels.sh <org>/korus-backend <org>/korus-frontend <org>/korus-infra
#
# 필요: gh CLI 로그인 상태 (gh auth login), 대상 레포에 Write 이상 권한
set -euo pipefail

if [[ $# -eq 0 ]]; then
  echo "usage: $0 <owner>/<repo> [<owner>/<repo> ...]" >&2
  exit 1
fi

# 형식: 이름|색상(hex)|설명
LABELS=(
  "bug|d73a4a|버그 리포트"
  "feature|a2eeef|새 기능"
  "refactor|fbca04|리팩토링 (동작 변경 없음)"
  "chore|cfd3d7|문서, CI/CD, 인프라, 의존성, 설정 등 기능 외 작업"
  "docs|0075ca|📝 문서 작업"
  "ci|5319e7|🚀 CI/CD, 자동화 작업"
  "test|0e8a16|🧪 테스트 작업"
  "priority: high|b60205|우선순위 높음"
  "priority: medium|ff9f1c|우선순위 보통"
  "priority: low|c2e0c6|우선순위 낮음"
)

for repo in "$@"; do
  echo "==> ${repo}"
  for entry in "${LABELS[@]}"; do
    IFS='|' read -r name color desc <<<"${entry}"
    gh label create "${name}" --repo "${repo}" --color "${color}" --description "${desc}" --force
  done
done
