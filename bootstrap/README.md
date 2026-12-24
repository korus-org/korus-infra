# `bootstrap/` — 계정 공용 부트스트랩 (`INFRA-002`)

`shared/` · `dev/` · `demo/` 환경이 공통으로 사용하는 **원격 State 저장소, GitHub OIDC 인증 기반, 월별 예산 알림**을 최초 1회 생성합니다.

## 생성되는 리소스

1. **S3 원격 State 버킷** (`<project>-tfstate-<account_id>-<region>`)
   - 서버 측 암호화(`AES256`), 버전 관리(`Enabled`), 퍼블릭 접근 4종 완전 차단, 비암호화(HTTP) 전송 거부 정책 적용
   - Terraform `1.10+` 네이티브 S3 잠금(`use_lockfile = true`)을 사용하므로 별도 DynamoDB 테이블이 필요 없습니다.
2. **GitHub Actions OIDC Provider** (`https://token.actions.githubusercontent.com`)
   - 장기 AWS Access Key 없이 `korus-infra`, `korus-backend` 워크플로가 단기 자격 증명을 발급받기 위한 계정 단위 신뢰 주체
   - 이미 계정에 존재하는 경우 `create_github_oidc_provider = false`로 기존 Provider를 참조합니다.
3. **AWS Budgets 월별 비용 알림** (`<project>-monthly-cost`)
   - 월 기준 금액(`monthly_budget_limit_usd`, 기본 `$45`) 대비 **실사용 50% · 80%**, **예측 100%** 초과 시 이메일 알림 발송

---

## 최초 1회 적용 및 State 이관 절차

### 1. 사전 점검 실행

저장소 루트에서 허용 리전과 기존 OIDC Provider 존재 여부를 먼저 확인합니다.

```bash
./scripts/preflight-check.sh
```

### 2. 로컬 State로 최초 `apply`

개인 이메일이 저장소에 남지 않도록 `TF_VAR_budget_alert_email` 환경변수로 주입합니다.

```bash
cd bootstrap
export TF_VAR_budget_alert_email="alert@example.com"

# 기본 리전은 시드니(ap-southeast-2)입니다.
# 서울로 전환할 때는 -var="aws_region=ap-northeast-2" 추가
terraform init
terraform apply
```

출력된 `tfstate_bucket_name`과 `aws_region` 값을 확인합니다.

### 3. S3 원격 State로 마이그레이션

```bash
cp backend.tf.example backend.tf
# backend.tf의 bucket, region 값을 방금 출력된 값으로 수정한 뒤 실행:
terraform init -migrate-state
```

이관이 끝난 뒤 로컬에 남은 `terraform.tfstate`, `terraform.tfstate.backup` 파일을 삭제하고 변경 사항이 0건인지 검증합니다.

```bash
rm -f terraform.tfstate terraform.tfstate.backup
terraform plan # "No changes. Your infrastructure matches the configuration." 확인
```

`backend.tf`에는 AWS 계정 ID가 들어가므로 커밋하지 않습니다.

---

## AWS 접속 없이 검증

```bash
terraform init -backend=false
terraform validate
terraform test
```

`backend.tf`를 만들기 전이나 새로 받은 저장소에서 실행합니다.

---

## 프로젝트 최종 종료 시 정리 순서

1. 하위 상태(`demo/` → `dev/` → `shared/`)를 먼저 모두 `destroy`합니다.
2. `bootstrap/`을 로컬 state로 되돌리거나, `state_bucket_force_destroy = true` 적용 후 `terraform destroy`로 State 버킷·OIDC·예산을 정리합니다.
