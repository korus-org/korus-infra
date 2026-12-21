# GitHub 작업 컨벤션

이 문서는 `korus-infra`의 기본 작업 기준입니다.

## 브랜치

최신 `main`을 기준으로 작업 브랜치를 만듭니다. 이름은 `<type>/<짧은-kebab-case-설명>`을 사용합니다.
예: `feat/add-vpc`, `fix/update-policy`. 필요하면 이슈 번호를 포함합니다.

## 커밋과 PR 제목

`<type>(<scope>): <요약>` 형식을 사용합니다. scope는 선택 사항입니다.
type은 `feat`, `fix`, `docs`, `refactor`, `chore`를 사용합니다. 예: `chore(ci): add validation workflow`.
커밋은 하나의 목적에 집중하고, PR 제목에도 같은 형식을 사용합니다.

## Pull request

작업 브랜치에서 `main`으로 PR을 엽니다. 본문에는 목적, 주요 변경, 검증 결과, 인프라 영향과 롤백 방법, 관련 이슈를 적습니다.
충돌과 미해결 리뷰 대화를 해결하고 설정된 검증 결과를 확인한 뒤 Squash merge합니다.
현재 인프라 저장소의 필수 승인 수는 0명입니다. 필수 CI 체크가 추가되면 통과해야 합니다.

## 보안과 배포

이 저장소는 공개되어 있으므로 비밀값, 토큰, Terraform state와 민감한 파일을 커밋하지 않습니다.
배포는 워크플로와 production 환경 설정에 따릅니다. PR 머지 자체가 배포 완료를 의미하지는 않습니다.
