# KORUS 인프라 구현 작업표

기준 아키텍처는 [KORUS RAG 인프라 설계](rag-infrastructure.md)이며, 저장소 협업 규칙은 [AGENTS.md](../AGENTS.md)와 [CONTRIBUTING.md](../CONTRIBUTING.md)를 따른다.

## 프로젝트 목표와 작업 범위

본 작업표의 목표는 **본격적인 백엔드 비즈니스(RAG) API와 프론트 기능 개발에 들어가기 전**, 3개 저장소(`korus-infra`, `korus-backend`, `korus-frontend`) 분리 구조를 확립하고 **`korus-infra` 중심의 인프라·3종 커스텀 도메인·모니터링 배포 파이프라인을 발표 수준으로 선행 완성**하는 것이다.

### 확정된 핵심 설계 결정

| 항목 | 확정 내용 | 설계 반영 포인트 |
| --- | --- | --- |
| **3종 커스텀 도메인** | `www.<도메인>`(프론트, 루트는 `www`로 이동) · `api.<도메인>`(백엔드) · `monitor.<도메인>`(모니터링) | 와일드카드 ACM 인증서(`*.<도메인>`) 1개로 통합 적용. 단일 ALB HTTPS(443) 호스트 기반 라우팅으로 추가 ALB 비용 0원 유지 |
| **리전** | **시드니 `ap-southeast-2`로 시작, 이후 서울 `ap-northeast-2`로 전환** | 현재 조직 계정은 SCP로 서울이 차단돼 있어 시드니에 먼저 배포. 리전과 가용 영역은 변수로만 지정하고 코드에 고정하지 않음. 리전별 자원(VPC, ACM 인증서, S3, ECR, Parameter Store)은 옮겨지지 않으므로 서울 전환 시 새로 생성 |
| **백엔드·관측 배포 단위** | **앱 서버(`FastAPI + Alloy`)와 모니터링 서버(`Prometheus + Grafana + Loki`) 분리** | 앱은 ASG `t3.micro` 1~3대(`FastAPI` + Docker JSON 로그를 보내는 경량 `Alloy`), 모니터링은 ASG 밖 전용 **`t3.small` 1대**(`Prometheus` + `Grafana` + `Loki` + Discord 알림)에서 실행. 앱 서버가 스케일 인·교체되어도 메트릭과 `request_id` 로그가 모니터링 서버에 보존되며, `korus-infra`의 SSM 배포 체계로 서버별 배포·헬스 검증·롤백 |
| **모니터링 보안 경계** | `Grafana`(`3000`)만 `monitor.<도메인>`으로 연결, `Prometheus`(`9090`)·`Loki`(`3100`)·`/metrics`는 외부 완전 차단 | `Loki`(`3100`)는 `sg-app`에서 오는 내부 로그 푸시만 허용. Grafana는 Parameter Store `SecureString` 관리자 암호·Discord 웹훅 주입 + 회원가입·익명 접속 비활성화(`enable_monitor_ingress` 토글로 외부 노출 즉시 차단 가능) |
| **인프라 PR 보안 검증** | **`TFLint` + `Trivy IaC` 정적 보안 스캔 적용 (DevSecOps)** | `korus-infra` PR마다 `fmt · validate · test`에 더해 `TFLint`와 `Trivy IaC`로 퍼블릭 노출·미암호화·과도한 SG 포트 개방을 배포 전에 자동 차단 |
| **통신 구간별 암호화** | **인터넷 구간은 HTTPS, VPC 안에서 앱·Grafana로 가는 연결은 HTTP** | TLS는 ALB 443(ACM 인증서)에서 끝내고 `tg-app`(8000)과 `tg-grafana`(3000)는 HTTP로 구성. 서버에는 인증서를 두지 않고 SG로 접근 제한. RDS(`rds.force_ssl = 1`)와 외부 API 호출은 TLS 유지. [결정 이유](rag-infrastructure.md#vpc-안에서는-http를-쓰는-이유) |
| **RDS 기동 정책** | **코드는 완성하되 기본값 `enable_rds = false`로 비활성화** | 선행 인프라 구축 단계에서는 일일 `dev/` 생성·삭제 시간(약 15분 단축)과 비용을 절약하고, 백엔드 DB 작업 착수 시 `enable_rds = true` 한 줄로 즉시 기동 |
| **후속 단계 분리** | 실제 RAG 색인·검색 API, 집 노트북 워커(`worker.<도메인>:8443`)는 제외 | 인프라 코드에는 확장용 변수 토글(`enable_rds`, `enable_worker_mtls`)만 열어 두어 추후 재설계 없이 활성화 |

---

## 작업 진행 원칙

- **작업 단위**: 작업 코드(`INFRA-001` ~ `INFRA-013`) 하나를 한 에이전트(또는 담당자)의 **이슈 1개 → 브랜치 1개 → PR 1개** 구현 단위로 사용한다.
- **저장소 경계**: 인프라 코드와 배포 스크립트·워크플로는 모두 **`korus-infra`**에서 작업한다. `korus-backend`(더미 FastAPI + Prometheus/Grafana `compose.yaml`·프로비저닝)와 `korus-frontend`(더미 헬스 확인 화면 + Vercel 배포 워크플로)는 인프라 연동 검증용 최소 구성만 맞춘다.
- **브랜치와 PR (`korus-infra`)**: 최신 `origin/main`에서 `<type>/<이슈번호>-<짧은-설명>` 브랜치를 만들고 `main` 대상으로 PR을 연다(`Closes #<번호>`, 담당자 `@me`, **Squash and merge**).
- **비용·보안·이관 원칙**:
  - `dev/`와 `demo/`는 동시에 하나만 가동하며, 일일 실습 후 `dev/`만 `destroy`하고 잔여 과금 자원(EIP·NAT·ALB·RDS·EC2) 0개를 확인한다.
  - 장기 Access Key·비밀값·`*.tfstate*`·개인정보 `*.tfvars`는 커밋하지 않으며, 모든 GitHub OIDC 신뢰 정책은 `var.github_org`(기본 `"korus-org"`)로 변수화한다.

---

## 의존성 흐름

```mermaid
flowchart TD
    I001["INFRA-001 사전 점검 및 korus-infra 기본 설정"] --> I002["INFRA-002 bootstrap 원격 State · OIDC · Budgets"]
    I002 --> I003["INFRA-003 shared VPC · S3 Endpoint · SG 체이닝 (8000·3000·3100·5432)"]
    I003 --> I004["INFRA-004 shared Route 53 · 와일드카드 ACM · S3 · ECR · SSM"]
    I004 --> I005["INFRA-005 shared OIDC 역할 · TFLint/Trivy 보안 CI · Terraform CD"]
    I003 --> I006["INFRA-006 모듈 Edge (NAT · ALB api/monitor 호스트 라우팅)"]
    I004 --> I006
    I003 --> I007["INFRA-007 모듈 DB (격리 RDS 코드 · enable_rds=false 기본)"]
    I006 --> I008["INFRA-008 모듈 Compute (앱 ASG+Alloy · 모니터링 t3.small+Loki · 경보)"]
    I007 --> I008
    I005 --> I009["INFRA-009 dev/ · demo/ 상태 분리 및 일일 생성·삭제 워크플로"]
    I008 --> I009
    I009 --> I010["INFRA-010 SSM 앱(FastAPI+Alloy)·모니터링(PLG) 배포·롤백"]
    I010 --> I011["INFRA-011 백엔드 연동 — FastAPI + Prometheus/Grafana/Loki/Alloy 배포"]
    I010 --> I012["INFRA-012 프론트 연동 — Vercel 배포 + 3종 도메인 HTTPS E2E"]
    I011 --> I013["INFRA-013 통합 리허설(3종 도메인·대시보드·복구·삭제 0원) 및 런북"]
    I012 --> I013
```

---

## Phase 0. 사전 준비와 부트스트랩 (`bootstrap/`)

| 코드 | 상태 | 담당 작업과 주요 산출물 | 완료 기준 |
| --- | --- | --- | --- |
| `INFRA-001` | 완료 | **사전 점검과 저장소 기본 설정** · `.gitignore`, `.editorconfig`, `scripts/preflight-check.sh` | `.terraform/`, `*.tfstate*`, `*.tfvars`, `.DS_Store`가 제외되고 `.terraform.lock.hcl`은 유지된다. 점검 스크립트로 배포 계정의 서울(`ap-northeast-2`) 권한, `t3.micro` 제공 AZ 2개(`2a`·`2c`), RDS PostgreSQL 16 지원 버전, 적용할 커스텀 도메인 준비 상태를 확인해 기록한다. |
| `INFRA-002` | 검증 대기 | **공용 부트스트랩** · `bootstrap/versions.tf`, `variables.tf`, `main.tf`, `outputs.tf`, `README.md` | 암호화·버전 관리·퍼블릭 차단을 적용한 Terraform State S3 버킷(`use_lockfile = true`), GitHub OIDC Provider(`token.actions.githubusercontent.com`), 월별 AWS Budgets 알림(실사용 50%·80%, 예측 100%, `TF_VAR_budget_alert_email` 주입)을 생성하고 state를 S3로 이관한 뒤 재실행 시 변경이 0건이다. |

---

## Phase 1. 상시 유지 공용 골격 (`shared/`)

매일 삭제하지 않고 프로젝트 기간 유지하는 저비용·무과금 기반 계층이다.

| 코드 | 상태 | 담당 작업과 주요 산출물 | 완료 기준 |
| --- | --- | --- | --- |
| `INFRA-003` | 검증 대기 | **VPC 3계층 서브넷·S3 엔드포인트·SG 체이닝** · `shared/backend.tf`, `versions.tf`, `variables.tf`, `network.tf`, `security_groups.tf`, `outputs.tf`, `tests/network.tftest.hcl`, `README.md` | VPC(`10.42.0.0/16`)와 AZ A·C의 퍼블릭·앱·DB 서브넷 6개, IGW, 라우팅 테이블, S3 Gateway Endpoint(배포 번들·문서 버킷 + ECR S3 레이어 읽기 정책)가 생성된다. `sg-alb`(443 인바운드 → `sg-app` 8000 및 `sg-monitor` 3000 아웃바운드), `sg-app`(`sg-alb`·`sg-monitor` 8000 인바운드 → `sg-db` 5432, `sg-monitor` 3100 Alloy 로그 전송 및 외부 443 아웃바운드), `sg-monitor`(`sg-alb` 3000 및 `sg-app` 3100 Loki 인바운드 → `sg-app` 8000 및 외부 443 아웃바운드), `sg-db`(`sg-app` 5432 인바운드 전용)가 직전 SG만 참조하며, Prometheus(9090)·외부 Loki(3100)·SSH(22)·기본 전체 송신 규칙과 DB 인터넷 경로가 없다. *(`sg-app → sg-monitor` TCP 3100 규칙은 `INFRA-008`에서 보강 완료)* |
| `INFRA-004` | 검증 대기 | **커스텀 도메인·와일드카드 ACM·저장소·관측 기반** · `shared/dns_acm.tf`, `storage_registry.tf`, `observability.tf` | Route 53 호스팅 영역과 `<도메인>` + `*.<도메인>` 와일드카드 ACM 인증서가 DNS 검증으로 `ISSUED` 상태가 된다(`api`, `monitor` 공용). 비공개 S3 버킷(배포 설정 번들 및 추후 문서·CA 보관용), ECR(`korus-backend` + 이미지 수명주기 정책), Parameter Store 경로 틀(`/korus/dev/*`, `/korus/demo/*` — 이미지 다이제스트 placeholder 포함, `grafana_admin_password`·`discord_webhook_url` `SecureString`은 CLI로 별도 주입), CloudWatch 로그 그룹(14일 보관), SNS 경보 토픽이 생성된다. |
| `INFRA-005` | 검증 대기 | **GitHub OIDC 역할 분리 · `TFLint`/`Trivy IaC` 보안 스캔 · `korus-infra` CI/CD** · `.tflint.hcl`, `shared/iam_ci.tf`, `.github/workflows/terraform-ci.yml`, `.github/workflows/shared-apply.yml` | PR마다 `fmt · validate · test`와 함께 **`TFLint` 및 `Trivy IaC` 정적 보안 스캔**(퍼블릭 S3, 과도한 SG 포트, 미암호화 볼륨, IMDSv1 차단)이 자동 실행된다. `var.github_org` 변수 기반 OIDC 역할 5종(`infra-plan`, `infra-shared-apply`, `infra-dev-lifecycle`, `infra-demo-apply`, `backend-deploy`)이 최소 권한으로 생성되고 PR `plan` 코멘트와 `main` 머지 시 `shared` 반영 워크플로가 동작한다. |

---

## Phase 2. 환경 스택 모듈과 `dev/` · `demo/` 개폐 자동화 (`modules/env_stack/`, `dev/`, `demo/`)

| 코드 | 상태 | 담당 작업과 주요 산출물 | 완료 기준 |
| --- | --- | --- | --- |
| `INFRA-006` | 검증 대기 | **환경 모듈 — NAT · ALB(`api`·`monitor` 호스트 라우팅) · Alias** · `modules/env_stack/nat/`, `modules/env_stack/alb/` | AZ A 퍼블릭 NAT Gateway + EIP 및 앱 라우팅 테이블 기본 경로, 2 AZ 퍼블릭 ALB(`sg-alb`), 단일 HTTPS 443 리스너의 호스트 기반 라우팅을 구성한다 — ① `api.<도메인>`: 허용한 경로(`/health`, `/health/db`, `/api/*`)만 `tg-app`(HTTP 8000, 헬스체크 `/health`)으로 전달하고 `/metrics`는 모든 호스트에서 `403` 차단, ② `monitor.<도메인>`(`enable_monitor_ingress = true` 기본값): `tg-grafana`(HTTP 3000, 헬스체크 `/api/health`)로 전달, ③ 미지정 호스트와 경로는 `404` 반환(추후 워커 mTLS 8443은 `enable_worker_mtls = false` 토글로 준비). Route 53 `api`·`monitor` Alias와 EIP·NAT 경로가 모듈 삭제 시 함께 제거된다. |
| `INFRA-007` | 검증 대기 | **환경 모듈 — 격리 RDS 코드 작성(`enable_rds = false` 기본)** · `modules/env_stack/rds/` | `count = var.enable_rds ? 1 : 0`(기본값 `false`) 조건으로 `db.t4g.micro` Single-AZ PostgreSQL 16(암호화 gp3 20GB, `sg-db`, `publicly_accessible = false`, `rds.force_ssl = 1`, `manage_master_user_password = true`, `dev`/`demo` 삭제 보호·백업 분기)을 구현한다. `enable_rds = false`와 `true` 양쪽 모두 `terraform validate` 및 `plan` 검증을 통과해 추후 변수 1줄로 즉시 DB를 켤 수 있다. |
| `INFRA-008` | 검증 대기 | **환경 모듈 — 앱 ASG(`FastAPI + Alloy`), 모니터링 EC2(`t3.small` · `Prometheus + Grafana + Loki`)와 경보** · `modules/env_stack/app/`, `modules/env_stack/monitoring/`, `modules/env_stack/rds/alarms.tf` | **공통**: AL2023 x86_64에 1 GiB 스왑 파일, 암호화 gp3 루트 볼륨(앱 8GB · 모니터링 16GB, 종료 시 삭제), `Docker`와 `Docker Compose`(버전·체크섬 고정 설치), Docker 로그 용량 제한, `cpu_credits = "standard"`, 공인 IP 없음, IMDSv2(`hop_limit = 2`)를 적용한다. **앱(`t3.micro`)**: Launch Template과 ASG(`1·1·3`)를 만들고 **`tg-app`만 연결**한다. `Project=korus`·`Role=app` 태그를 전파하고 부팅 시 `FastAPI`와 Docker stdout JSON 로그를 모니터링 서버 `:3100`으로 밀어 넣는 `Alloy`를 함께 기동한다. **모니터링(`t3.small`, 2 GiB RAM)**: ASG 밖의 EC2 1대(`sg-monitor`, AZ A, `Role=monitoring` 태그)를 `tg-grafana`에 등록하고 `Prometheus`·`Grafana`·`Loki`(7일 보관)를 기동한다(`sg-app → sg-monitor` TCP 3100 허용). 전용 IAM 역할에 `ec2:DescribeInstances`와 `grafana_admin_password`·`discord_webhook_url` 읽기를 허용하고 앱 역할에는 이를 차단한다. **경보**: `tg-app`·`tg-grafana` 비정상 대상을 포함한 CloudWatch 경보(`enable_rds` 조건부 포함)를 SNS에 연결한다. |
| `INFRA-009` | 검증 대기 | **`dev/`·`demo/` 상태 분리와 일일 생성·삭제·야간 자동 종료 워크플로** · `dev/*`, `demo/*`, `.github/workflows/dev-env.yml`, `.github/workflows/demo-deploy.yml`, `scripts/check-leftovers.sh` | `dev/`와 `demo/`가 별도 S3 state 키와 GitHub Environment로 분리되고 동시 가동 방지 점검과 `concurrency` 직렬화가 적용된다. `dev/`는 야간 자동 종료(KST 02:00, Repository Variable `DEV_SKIP_NIGHTLY`로 건너뛰기, 결과 Discord 알림)를 둔다. `enable_rds = false` 기본값으로 `dev/` 일일 생성·삭제가 빠르게 완료되며, `plan -destroy`에 `shared/`·`bootstrap/`·`demo/` 자원이 0건이고 삭제 후 `check-leftovers.sh`에서 시간당 과금 잔여 자원이 0개로 확인된다. |

---

## Phase 3. 더미 앱 · 풀스택 관측(`Prometheus + Grafana + Loki + Alloy`) · 3종 도메인 배포 완성 (최종 마일스톤)

세 저장소가 분리된 상태에서 **`korus-backend`의 FastAPI + Alloy(앱 서버) 및 Prometheus + Grafana + Loki(모니터링 서버)** 와 **`korus-frontend`의 더미 화면**을 `www.` · `api.` · `monitor.` 3종 커스텀 도메인으로 자동 배포한다.

| 코드 | 상태 | 담당 작업과 주요 산출물 | 완료 기준 |
| --- | --- | --- | --- |
| `INFRA-010` | 검증 대기 | **SSM 앱·모니터링 서버별 배포·헬스 검증·롤백 스크립트** · `scripts/ssm-deploy.sh`(Actions에서 실행), `scripts/server-deploy.sh`(서버에서 실행), `scripts/tests/`, `.github/workflows/deploy-scripts-ci.yml` | 배포 대상(`app` 또는 `monitoring`)을 인자로 받아 EC2 `Role` 태그로 서버를 고르고 한 대씩 배포한다. 대상 서버는 `korus-backend` 배포 워크플로가 올린 이미지 다이제스트와 번들을 내려받아 `docker compose pull && docker compose up -d --remove-orphans`로 반영한다. 함께 쓸 compose 파일은 번들의 `.env`에 `COMPOSE_FILE`로 적고, 모니터링에는 `--force-recreate`를 붙인다. 앱은 FastAPI(`/health`)와 `Alloy` 기동 상태를, 모니터링은 Prometheus(`/-/healthy`)·Grafana(`/api/health`)·Loki(`/ready`)를 서버 안에서 확인하고, 실패한 대상만 직전 다이제스트·번들로 자동 롤백한다. 모니터링 배포가 실패해도 앱은 그대로 유지된다. |
| `INFRA-011` | 검증 대기 | **백엔드 연동 — FastAPI + Prometheus/Grafana/Loki/Alloy 자동 배포** · `korus-backend`(FastAPI `/health`·`/health/db`·`/metrics`, 앱+Alloy용 서버 `compose`, `monitoring/`의 서버용 `Prometheus·Grafana·Loki` 구성, `.github/workflows/deploy.yml`) 연동 검증 | `korus-backend` `main` 반영 시 ECR 푸시와 SSM 배포가 자동 실행된다. ① `https://api.<도메인>/health` 200 응답(`enable_rds=false`일 때 DB 비활성 상태 정상 구분), ② `https://api.<도메인>/metrics` 외부 직접 접근 `403` 차단, ③ `Prometheus`(내부 9090, 3일 보관)가 EC2 태그로 앱 서버를 모두 찾아 `/metrics`를 스크레이프하고 각 앱 서버의 `Alloy`가 Docker JSON 로그를 모니터링 서버 `Loki`(내부 3100, 7일 보관)로 전송, ④ **`https://monitor.<도메인>` 접속 시 관리자 로그인 후 FastAPI 메트릭 대시보드와 `korus-logs`(`request_id` JSON 로그 추적) 대시보드가 모두 실시간 조회**되며 Discord 장애·배포 알림이 동작한다. |
| `INFRA-012` | 대기 | **프론트 연동 — Vercel 자동 배포와 3종 도메인 E2E** · `shared/vercel.tf`(또는 Vercel 도메인·환경변수 구성) 및 `korus-frontend/.github/workflows/deploy.yml` 연동 검증 | `korus-frontend` `main` 반영 시 Actions CLI(`vercel pull` → `build --prod` → `deploy --prebuilt --prod`)로 배포되고 `www.<도메인>` 커스텀 도메인이 연결된다. 브라우저에서 `https://www.<도메인>` 접속 시 TLS·CORS 오류 없이 `https://api.<도메인>/health` 응답을 화면에 표시하고, 해당 호출의 메트릭과 `request_id` 로그가 `https://monitor.<도메인>`에 실시간 반영된다. |
| `INFRA-013` | 대기 | **통합 리허설(3종 도메인·메트릭/로그 대시보드·복구·일일 삭제 0원) 및 운영 런북** · `docs/rehearsal-runbook.md` | ① `www.` · `api.` · `monitor.` 3종 도메인 HTTPS 연동 및 실시간 메트릭·`request_id` 로그 조회 확인, ② 비인가 접근(`/metrics` 외부 호출, Grafana 무인증 접근, Prometheus 9090 · Loki 3100 외부 접근, SSH) 차단 확인, ③ 앱(`t3.micro`)·모니터링(`t3.small`) 각각의 메모리·스왑 여유 실측, 앱 EC2 강제 종료 시 ASG 자동 복구 및 종료된 앱 인스턴스의 로그가 모니터링 서버 `Loki`에 보존되는지 확인, ④ `dev` `destroy` 후 잔여 과금 리소스 0개와 생성·삭제 소요 시간을 실측해 런북에 기록한다. |

---

## Phase 4. k3s·GitOps 전환 (`modules/env_stack/k3s/`, `korus-gitops`)

기존 구성을 먼저 배포해 기준값을 잰 뒤 `dev/`에만 k3s를 적용한다. 결정 이유와 `demo/` 적용 기준은 [k3s·GitOps 전환 설계](k3s-gitops-design.md)에, 세부 완료 조건은 각 이슈에 있다. `INFRA-009`의 이슈는 [#62](https://github.com/korus-org/korus-infra/issues/62)다.

| 코드 | 상태 | 담당 작업과 주요 산출물 | 완료 기준 |
| --- | --- | --- | --- |
| `INFRA-014` | 대기 | **앱 ASG 증설 정책과 k6 기준값** ([#63](https://github.com/korus-org/korus-infra/issues/63)) · `modules/env_stack/app/`, `loadtest/k6/` | 부하에 따라 서버가 늘고 줄며, 3회 측정한 기준값이 기록된다. |
| `INFRA-015` | 대기 | **Helm 차트와 로컬 HPA** ([#64](https://github.com/korus-org/korus-infra/issues/64)) · `korus-gitops/charts/korus-backend/` | k3d에서 Pod가 1→4→1로 바뀌고, 부하 중 배포해도 실패한 요청이 없다. |
| `INFRA-016` | 대기 | **ArgoCD·ESO 로컬 검증** ([#65](https://github.com/korus-org/korus-infra/issues/65)) · `korus-gitops` | 새 k3d 클러스터에서 부트스트랩 한 번으로 앱까지 뜨고, 커밋을 되돌려 롤백된다. |
| `INFRA-017` | 대기 | **k3s 서버 모듈과 `app_runtime` 전환** ([#66](https://github.com/korus-org/korus-infra/issues/66)) · `modules/env_stack/k3s/` | `compose`의 `plan`은 그대로이고, k3s `dev/`는 사람이 개입하지 않고 정상이 된다. |
| `INFRA-018` | 대기 | **Pod 단위 지표·로그** ([#67](https://github.com/korus-org/korus-infra/issues/67)) · `shared/security_groups.tf`, `korus-backend/monitoring/` | 중복 집계 없이 Pod별 지표가 보이고, 종료된 Pod의 로그를 찾을 수 있다. |
| `INFRA-019` | 대기 | **백엔드 배포를 GitOps로 연결** ([#68](https://github.com/korus-org/korus-infra/issues/68)) · `korus-backend/.github/workflows/deploy.yml` | 백엔드 `main` 병합만으로 배포되고, SSM 앱 배포와 충돌하지 않는다. |
| `INFRA-020` | 대기 | **비교 측정과 시연 구성 결정** ([#69](https://github.com/korus-org/korus-infra/issues/69)) | ASG와 k3s의 비교표와 `demo/` 구성 결정이 기록된다. |
| `INFRA-021` | 대기 | **k3s 워커 추가와 Pod 분산** ([#73](https://github.com/korus-org/korus-infra/issues/73)) · `modules/env_stack/k3s/`, `shared/security_groups.tf`, `korus-gitops` | (선택 단계) 워커가 자동으로 붙고, 워커 한 대를 종료해도 응답이 이어진다. |

---

## 저장소별 역할 분담 요약

| 저장소 | 본 프로젝트에서 담는 범위 |
| --- | --- |
| **`korus-infra` (주 작업 대상)** | Terraform 전체(`bootstrap/`, `shared/`, `modules/env_stack/`, `dev/`, `demo/`), 3종 도메인·와일드카드 ACM, OIDC 역할 5종, `TFLint`·`Trivy IaC` 보안 스캔 CI, SSM 앱·모니터링 서버별 배포·롤백 스크립트, 일일 개폐 워크플로, 리허설·운영 런북 |
| **`korus-backend` (연동 검증용 최소 구성)** | FastAPI(`/health`, `/health/db`, 내부 `/metrics`, `LOG_FORMAT=json`) + **앱 서버용 `Alloy` 및 모니터링 서버용 `Prometheus` · `Grafana` · `Loki` 컨테이너 정의(`monitoring/` 프로비저닝·알림 설정)** + ECR/S3/SSM 자동 배포 워크플로 (`deploy.yml`) |
| **`korus-frontend` (연동 검증용 최소 구성)** | 초기 세팅 위에 `VITE_API_BASE_URL`(`https://api.<도메인>`) 헬스체크 표시 더미 화면 + Vercel CLI 자동 배포 워크플로 (`deploy.yml`) |

---

## 인계 기록

> 각 작업 코드를 완료한 에이전트는 아래에 `### INFRA-00X <제목>` 절을 추가하고 **브랜치·PR·커밋 해시, 실제 검증 명령과 결과, 다음 코드 작업자가 알아야 할 출력값이나 주의사항**을 짧게 남긴다.

### INFRA-001 사전 점검과 저장소 기본 설정

저장소 기본 제외 규칙([.gitignore](../.gitignore)), 포맷 기준([.editorconfig](../.editorconfig)), 배포 전 계정·리전 사전 점검 스크립트([preflight-check.sh](../scripts/preflight-check.sh))를 추가했다. (이슈 #12 · PR #13 · `af23474`)

- `git check-ignore`로 `**/.terraform/*`, `*.tfstate*`, `*.tfvars`, `.DS_Store`, 인증서/개인키가 제외되고 `bootstrap/.terraform.lock.hcl`은 추적 대상임을 확인했다.
- `./scripts/preflight-check.sh` 실측 결과 (로컬 `Terraform v1.17.3`, `aws-cli/2.43.7`, `gh 2.87.3`):
  - **조직 정책(SCP) 리전 확인**: 현재 연결된 AWS 조직 계정에서는 SCP 정책으로 `ap-northeast-2`(서울)가 명시적으로 차단되어 있고 **`ap-southeast-2`(시드니)** 만 허용됨을 확인했다. 별도 팀 계정(서울 허용)을 쓰지 않고 현재 조직 계정에 배포할 경우 `aws_region = "ap-southeast-2"`를 사용해야 하므로 `INFRA-002`부터 리전을 변수(`ap-northeast-2` / `ap-southeast-2`)로 지원하도록 구성한다.
  - **가용 영역 및 엔진**: `ap-southeast-2a`·`2b`·`2c` 3개 AZ 모두 `t3.micro`를 제공하며, RDS PostgreSQL `16.16`(`pgvector` 지원 계열)과 AWS Budgets API 조회가 정상 동작한다.
  - **OIDC 및 도메인**: 현재 계정에 등록된 GitHub OIDC Provider가 없어 `INFRA-002`에서 `create_github_oidc_provider = true`로 신규 생성할 수 있다. Route 53 Hosted Zone은 아직 0개이므로 `INFRA-004` 착수 전 사용할 커스텀 도메인을 확정해야 한다.

### INFRA-002 공용 부트스트랩 (`bootstrap/`)

원격 Terraform State S3 버킷(`AES256` 암호화·버전 관리·퍼블릭 4종 차단·비암호화 HTTP 거부 정책), GitHub Actions OIDC Provider(`create_github_oidc_provider` 조건부 생성/참조), 월별 AWS Budgets 알림(실사용 50%·80%, 예측 100%)을 구성하는 `bootstrap/` 코드와 이관 가이드를 구현했다. ([bootstrap/](../bootstrap/) · [이관 런북](../bootstrap/README.md) · 이슈 #14)

- `hashicorp/aws v6.75.0` 기준으로 macOS(`darwin_arm64`)와 GitHub Actions 러너(`linux_amd64`, `linux_arm64`) 체크섬을 모두 [`.terraform.lock.hcl`](../bootstrap/.terraform.lock.hcl)에 고정했다.
- 검증 결과 (`Terraform v1.17.3`):
  - `terraform fmt -check -recursive`: 통과
  - `terraform validate`: 통과 (`Success! The configuration is valid.`)
  - 실제 AWS 읽기 전용 `terraform plan -var="aws_region=ap-southeast-2"`: 통과 (`Plan: 8 to add, 0 to change, 0 to destroy`, 리소스 삭제·교체 0건)
- **실제 리소스 생성(`apply`) 대기 안내**: 현재 조직 계정의 시드니(`ap-southeast-2`)에 먼저 배포하고 나중에 서울로 전환한다. `aws_region` 기본값은 `shared/`와 같은 시드니다(#37에서 변경). 위 검증 결과에는 변경 전 명령을 그대로 남겼다. 예산 알림 수신 이메일(`TF_VAR_budget_alert_email`)을 확정한 뒤 [bootstrap/README.md](../bootstrap/README.md)의 3단계 명령으로 최초 1회 `apply` 및 `terraform init -migrate-state`를 실행하면 `INFRA-002`가 최종 완료되며 출력된 `tfstate_bucket_name`·`github_oidc_provider_arn`을 `INFRA-003`~`005`(`shared/`)에서 사용한다.

### INFRA-003 VPC와 보안 그룹 (`shared/`)

VPC(`10.42.0.0/16`), 가용 영역 2개의 퍼블릭·앱·DB 서브넷 6개, IGW, 라우팅 테이블 4개, S3 Gateway Endpoint, 보안 그룹 4개와 규칙 11개를 코드로 작성했다. ([shared/](../shared/) · [적용 방법](../shared/README.md) · 이슈 #20)

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, AWS 접속 없음):
  - `terraform fmt -check -recursive`, `terraform validate`: 통과
  - `terraform test`: 3개 통과 (모의 자격 증명으로 만든 plan에서 `36 to add, 0 to change, 0 to destroy`)
  - 리전을 서울로 바꾼 복사본도 통과했다. SSH(22) 인바운드나 DB 송신 규칙을 추가한 복사본은 의도대로 실패했다.
- **실제 `plan`과 `apply`는 실행하지 않았다.** `INFRA-002`의 State 버킷이 먼저 필요하다.
- 다음 작업자가 알아야 할 점:
  - 문서의 `sg-alb` 등은 AWS에서 `korus-sg-alb` 형식으로 만든다. AWS가 `sg-`로 시작하는 이름을 허용하지 않는다.
  - S3 엔드포인트 정책에는 ECR 레이어 버킷과 함께 Amazon Linux 2023 패키지 버킷을 허용했다. 빠지면 앱 서버가 부팅할 때 Docker를 설치하지 못한다.
  - `INFRA-004`의 버킷은 `deploy_bucket_name`, `docs_bucket_name` 출력값과 같은 이름으로 만든다.
  - `INFRA-006`은 NAT 기본 경로를 `app_route_table_ids`에 별도 `aws_route`로 추가한다.

### INFRA-004 도메인·인증서·저장소·관측 기반 (`shared/`)

Route 53 호스팅 영역과 와일드카드 인증서, S3 버킷 2개, ECR, 환경별 이미지 다이제스트 파라미터, 로그 그룹 4개, 경보 이메일 토픽을 코드로 작성했다. ([shared/](../shared/) · [적용 방법](../shared/README.md) · 이슈 #43)

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, AWS 접속 없음):
  - `terraform fmt -check -recursive`, `terraform validate`, `./scripts/iac-scan.sh`: 통과
  - `terraform test`: 8개 통과 (모의 자격 증명으로 만든 plan에서 `62 to add, 0 to change, 0 to destroy`, 이 중 26개가 이번에 추가됨)
  - 퍼블릭 정책 허용, 버전 관리 해제, HTTP 허용, 버킷 이름 변경, 태그 덮어쓰기 허용, 와일드카드 누락 등 위반 10종을 하나씩 넣은 복사본은 `terraform test`가 의도대로 실패했다. 퍼블릭 ACL 허용, 태그 덮어쓰기 허용, 이미지 스캔 해제는 Trivy도 잡았다. 리전을 서울로 바꾼 복사본은 통과했다.
- **실제 `plan`과 `apply`는 실행하지 않았다.** `INFRA-002` 배포와 도메인 확정이 먼저 필요하다. 인증서 `ISSUED`와 이메일 수신은 그때 확인한다.
- 다음 작업자가 알아야 할 점:
  - `shared/`를 적용할 때 `TF_VAR_domain_name`과 `TF_VAR_alert_email`이 필요하다. `INFRA-005`의 `plan`·`shared-apply` 워크플로에도 넣는다. 버킷 이름에 계정 ID가 들어가므로 공개 PR에 `plan`을 댓글로 남길 때는 가린다.
  - `INFRA-006`은 `acm_certificate_arn`, `route53_zone_id`, `domain_name` 출력값을 쓴다. `acm_certificate_arn`은 발급이 끝난 뒤에만 나온다.
  - `INFRA-008`은 `log_group_names`와 `alerts_topic_arn`을 쓴다. 첫 배포 전의 `backend_image_digest` 값은 `not-deployed`이므로, 부팅 스크립트는 `sha256:`으로 시작하지 않으면 이미지를 받지 않게 한다.
  - `INFRA-011`의 백엔드 배포는 같은 태그를 다시 올릴 수 없다. 워크플로를 재실행할 때는 이미 올린 이미지가 있는지 먼저 확인한다.
  - `grafana_admin_password`와 `discord_webhook_url`은 코드에 없다. [입력 방법](../shared/README.md#4-비밀값-입력)대로 CLI로 넣는다.

### INFRA-005 Terraform 자동 검사 (1단계)

AWS 로그인이 필요 없는 검사를 [terraform-ci.yml](../.github/workflows/terraform-ci.yml)로 먼저 추가했다. PR과 `main` 푸시마다 `terraform fmt`, `validate`, `test`를 실행한다. (이슈 #22)

- 형식 오류, 없는 리소스 참조, SSH(22) 인바운드 추가, 잠금 파일 누락을 각각 넣은 복사본에서 검사가 의도대로 실패했다.
- 다음 작업자가 알아야 할 점:
  - 검사 이름은 `terraform-check`다. 필수 검사로 지정할 때 이 이름을 쓴다.
  - `.tf` 파일이 있는 폴더를 자동으로 찾는다. `dev/`, `demo/`를 추가할 때는 `.terraform.lock.hcl`도 커밋해야 하며, 여기에 `linux_amd64` 해시가 있어야 한다.
  - 남은 작업은 OIDC 역할 5종, 실제 계정의 `plan` 코멘트, `shared-apply.yml`이다. `INFRA-002` 배포가 먼저 필요하다.

### INFRA-005 TFLint·Trivy 보안 검사 (2단계)

`terraform-check`에 TFLint와 Trivy IaC 검사를 추가했다. 검사 명령은 [iac-scan.sh](../scripts/iac-scan.sh)에 있고 CI와 로컬에서 같은 명령을 쓴다. (이슈 #41)

```bash
./scripts/iac-scan.sh          # TFLint와 Trivy 둘 다 (Docker 필요)
./scripts/iac-scan.sh trivy    # 하나만
```

- 버전: TFLint 0.66.0 (AWS 룰셋 0.50.0), Trivy 0.77.0. 도구 이미지는 digest로 고정했다. 2026년 3월에 Trivy 릴리스와 액션 태그가 공급망 공격을 받았고(GHSA-69fq-xp46-6x23), 이 저장소의 Actions 허용 목록이 서드파티 액션을 막을 수 있어 액션 대신 이미지를 직접 실행한다.
- 검증 결과 (AWS 접속 없음):
  - 현재 코드: `./scripts/iac-scan.sh` 통과 (TFLint 문제 0건, Trivy HIGH/CRITICAL 0건). `terraform fmt`, `validate`, `test` 통과.
  - 다음 위반을 하나씩 넣은 복사본에서 검사가 실패했다: 퍼블릭 S3(AWS-0086), 인터넷에 22번 또는 전체 포트 개방(AWS-0107), 암호화하지 않은 RDS(AWS-0080)와 EBS(AWS-0026), IMDSv2를 강제하지 않는 시작 템플릿(AWS-0130), 없는 RDS 인스턴스 클래스(TFLint).
- 다음 작업자가 알아야 할 점:
  - **Trivy는 5432 포트를 `0.0.0.0/0`에 여는 규칙을 잡지 않는다.** 심각도를 LOW까지 낮춰도 같다. `security_groups.tf`의 규칙 표를 고쳐서 열면 `shared`의 `terraform test`가 막지만, 표 밖에 규칙 리소스를 따로 추가하면 둘 다 통과한다. 보안 그룹 규칙은 표에서만 관리하고, 표 밖에 추가한 규칙은 리뷰에서 확인한다.
  - Trivy는 HIGH·CRITICAL만 실패로 처리한다. MEDIUM 이하(RDS 삭제 방지, IAM 인증, VPC Flow Logs 등)는 CI 로그에 나오지 않는다. TFLint는 warning만 있어도 실패한다.
  - `count = 0`인 리소스는 검사되지 않아서 스크립트가 컨테이너에 `TF_VAR_enable_rds=true`를 넣는다. 기본값이 꺼진 리소스를 새로 만들면 여기에 변수를 추가한다. CI job 전체에 설정하면 `rds_is_off_by_default` 테스트가 실패한다.
  - State 버킷의 SSE-S3 암호화는 `bootstrap/main.tf`의 `#trivy:ignore:AWS-0132`로 예외 처리했다. 고객 관리 KMS 키를 쓰기로 하면 이 줄을 지운다.
  - Trivy는 실행할 때 검사 규칙 묶음을 내려받는다. 버전을 고정해도 새 규칙 때문에 코드 변경 없이 실패할 수 있다.
  - 버전을 올릴 때는 `scripts/iac-scan.sh`의 태그와 digest를 함께 바꾼다. AWS 룰셋 버전은 `.tflint.hcl`에 있다.

### INFRA-005 GitHub OIDC 역할 5종과 `plan`·`shared` 반영 워크플로 (3단계)

장기 Access Key 없이 GitHub Actions가 AWS에 접근할 수 있도록 OIDC 역할 5종([shared/iam_ci.tf](../shared/iam_ci.tf)), PR `plan` 댓글 워크플로([terraform-ci.yml](../.github/workflows/terraform-ci.yml) `terraform-plan` 잡과 [terraform-plan-comment.js](../.github/scripts/terraform-plan-comment.js)), `main` 병합 시 `shared/` 자동 반영 워크플로([shared-apply.yml](../.github/workflows/shared-apply.yml))를 추가했다. (이슈 #50)

| 역할 | 신뢰 조건 (`StringEquals`) | 주요 권한 범위 |
| --- | --- | --- |
| `korus-infra-plan` | `repo:korus-org@371805748/korus-infra@1505512580:pull_request` | `shared`·`dev`·`demo` 상태 읽기(`-lock=false`), AWS 리소스 `Describe*`/`Get*` 읽기 전용 (`bootstrap` 상태·비밀값·`docs` 객체 차단) |
| `korus-infra-shared-apply` | `repo:korus-org@371805748/korus-infra@1505512580:environment:shared` | `shared/terraform.tfstate(.tflock)`와 `shared/` 자원, `korus-*` IAM 역할·정책 관리 |
| `korus-infra-dev-lifecycle` | `repo:korus-org@371805748/korus-infra@1505512580:environment:dev` | `shared` 상태 읽기 + `dev` 상태·자원만 관리(태그 `Project=korus`, `Environment=dev` 격리, 관리형 정책 3종 분할) |
| `korus-infra-demo-apply` | `repo:korus-org@371805748/korus-infra@1505512580:environment:demo` | `shared` 상태 읽기 + `demo` 상태·자원만 관리(태그 `Project=korus`, `Environment=demo` 격리, 관리형 정책 3종 분할) |
| `korus-backend-deploy` | `repo:korus-org@371805748/korus-backend@1505523827:ref:refs/heads/main` | `korus-backend` ECR 푸시(`ecr:DescribeImages` 포함), 배포 버킷 `dev/*`·`demo/*` 읽기·쓰기, `AWS-RunShellScript` + 태그 서버 `ssm:SendCommand`, `backend_image_digest` 기록 |

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, `Node v24.24.0`, AWS 접속 없음):
  - `terraform fmt -check -diff -recursive`, `terraform validate`, `./scripts/iac-scan.sh`: 통과 (TFLint 문제 0건, Trivy HIGH/CRITICAL 0건, `#trivy:ignore` 추가 없음)
  - `terraform test`: 전체 44개 통과 (`bootstrap` 2 + `shared` 19(신규 11) + `modules/env_stack` 23). `shared/` 모의 plan은 `84 to add, 0 to change, 0 to destroy`(이 중 20개 추가), 서울 리전(`ap-northeast-2`) 전환 테스트와 AWS 정책 크기 한도(인라인 10,240자 · 관리형 6,144자), OIDC 불변 주체(`use_immutable_subject`) 및 조직 이관 검증 통과.
  - `node --test .github/scripts/terraform-plan-comment.test.js`: 4개 통과 (AWS 계정 ID·민감값 마스킹, 삭제·교체 경고, 65KB 이하 절단, 동일 디렉터리 댓글 갱신).
  - 부정 검증: 신뢰 정책 `StringLike` 변경, `infra-plan` 쓰기 추가, `infra-plan`의 `bootstrap/*` 읽기, `dev`/`demo` 상태 교차 접근, `iam:PassRole` 와일드카드, `backend-deploy`의 `s3:DeleteObject`, `ec2:*` 와일드카드 등 7종 위반 복사본이 모두 `terraform test`에서 의도대로 실패했다. `*` 와일드카드는 Trivy(`AWS-0057`)도 잡았다.
- **실제 AWS에는 적용하지 않았다.** `INFRA-002`와 `INFRA-004` 최초 수동 `apply`가 먼저 필요하다. 그때까지 `TFSTATE_BUCKET`·`AWS_PLAN_ROLE_ARN` 변수가 비어 있어 `terraform-plan`과 `shared-apply`는 실패하지 않고 건너뛴다.
- 다음 작업자가 알아야 할 점:
  - 두 저장소는 GitHub OIDC 불변 주체(`use_immutable_subject = true`)가 켜져 있어 `gh api repos/korus-org/<저장소>/actions/oidc/customization/sub`로 확인한 `sub_claim_prefix`를 기본값으로 반영했다. 저장소를 다른 조직으로 옮길 때는 `github_org`와 함께 `github_org_id`·`github_infra_repo_id`·`github_backend_repo_id`도 갱신한다.
  - 최초 `shared/` 수동 적용 뒤 출력된 `ci_role_arns`를 [shared/README.md](../shared/README.md#5-github-actions-연동-infra-005) 절차대로 GitHub에 등록한다. **`shared`·`dev`·`demo` GitHub Environment는 반드시 배포 브랜치를 `main`으로만 제한**하고 `shared`·`demo`에는 승인자를 지정한다.
  - `INFRA-009`: `dev/`와 `demo/`의 `provider "aws"` `default_tags`에 `Project = var.project`와 `Environment = "dev"|"demo"`를 반드시 넣는다(`INFRA-008`의 Launch Template과 `nat/main.tf`의 NAT·EIP 격리에 필요). `dev-env.yml`은 `environment: dev`, `demo-deploy.yml`은 `environment: demo`에서 각 환경의 `AWS_ROLE_ARN`으로 로그인한다.
  - `INFRA-011`: `korus-backend`의 `deploy.yml`(#61)이 요구하는 `use_immutable_subject` `sub`와 `ecr:DescribeImages` 권한을 `korus-backend-deploy`에 반영했다.

### INFRA-006 환경 모듈 NAT·ALB (`modules/env_stack/`)

앱 서버가 외부로 나가는 경로(NAT Gateway 1개와 EIP, 앱 라우팅 테이블 2개의 기본 경로)와 사용자가 들어오는 경로(ALB, HTTPS 443 리스너, 대상 그룹 2개, `api`·`monitor` Alias)를 추가했다. 노트북 워커용 mTLS 8443은 `enable_worker_mtls`(기본값 꺼짐)로 켠다. (이슈 #36)

| 443으로 들어온 요청 | 결과 |
| --- | --- |
| 모든 호스트의 `/metrics` | `403` |
| `api`의 `/health`, `/health/db`, `/api/*` | `tg-app` (HTTP 8000) |
| `monitor`의 나머지 경로 | `tg-grafana` (HTTP 3000). `enable_monitor_ingress = false`이면 `404` |
| 그 밖의 호스트와 경로 | `404` |

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, AWS 접속 없음):
  - `terraform fmt -check -recursive`, `terraform validate`, `./scripts/iac-scan.sh`: 통과
  - `terraform test`: 13개 통과 (이 작업에서 9개 추가). 기본 상태는 `13 to add`, 워커를 켜면 `18 to add`이고 변경·삭제는 0건이다.
  - `api`의 모든 경로 허용, `/metrics` 규칙 순서 변경, 앱과 Grafana 대상 바꿈, 8443의 인증서 확인 해제처럼 규칙을 잘못 바꾼 복사본 12개는 모두 의도대로 실패했다.
- **실제 AWS에는 만들지 않았다.** `INFRA-009`에서 `dev/`를 만든 뒤 `https://api.<도메인>/%6Detrics`와 `https://monitor.<도메인>/%6Detrics`가 지표를 돌려주지 않는지 확인한다. AWS 문서는 [경로를 정규화한 뒤 규칙을 평가한다](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/rule-condition-types.html)고만 하고 인코딩을 푸는지는 적지 않았다.
- 다음 작업자가 알아야 할 점:
  - `INFRA-004`는 `domain_name`, `route53_zone_id`, `acm_certificate_arn`을 `shared/` 출력값으로 만든다. 모듈의 변수 이름과 같다.
  - `INFRA-008`은 앱 ASG를 `aws_lb_target_group.app`에, 모니터링 서버를 `aws_lb_target_group.grafana`에 연결한다. `enable_monitor_ingress = false`이면 `tg-grafana`의 상태 검사도 멈추므로 비정상 대상 경보를 함께 끈다.
  - `INFRA-008`과 `INFRA-010`은 앱 컨테이너에 `UVICORN_TIMEOUT_KEEP_ALIVE=130`을 설정한다. Uvicorn은 기본 5초 뒤 유휴 연결을 끊는데, [ALB의 유휴 시간(120초)보다 길어야](https://repost.aws/knowledge-center/elb-fix-high-latency-on-alb) 간헐적인 502를 피할 수 있다.
  - 모니터링 서버의 Grafana에는 `GF_METRICS_ENABLED=false`를 설정한다(`korus-backend`의 `monitoring/compose.server.yaml`). Grafana 13.4.1에서 설정 전에는 `/metrics`와 `/%6Detrics`가 모두 지표를 돌려줬고, 설정 후에는 로그인으로 보냈다. Prometheus는 Grafana 지표를 수집하지 않아 영향이 없다.
  - 앱에 `/api/` 밖의 공개 경로를 추가하면 `alb/main.tf`의 `api_paths`에도 적는다. ALB 제한 때문에 규칙 하나에 경로는 4개까지다. FastAPI의 `/docs`와 `/openapi.json`은 외부에서 `404`다.
  - 워커 API는 `/worker/` 아래에 만든다. `/api/` 아래에 두면 인증서 없이 443으로 호출할 수 있다. 8443 인바운드 규칙은 `shared/`의 규칙 표가 아니라 이 모듈에 있고 `worker_ingress_cidrs`에 적은 주소에만 열린다.
  - 기본 경로와 Alias는 `dev`와 `demo`가 같은 것을 쓴다. 한쪽이 켜진 상태에서 다른 쪽을 만들면 `apply`가 중간에 실패하므로 `INFRA-009`에서 먼저 점검한다.
  - `count`나 `for_each`로 꺼 둔 리소스를 추가하면 `scripts/iac-scan.sh`의 `TF_VAR_`에도 넣는다. 공개 ALB 지적(`AWS-0053`)은 의도한 것이라 `alb/main.tf`에서 예외 처리했다.

### INFRA-007 환경 모듈 RDS (`modules/env_stack/`)

`dev/`와 `demo/`가 함께 쓸 모듈에 PostgreSQL 16 RDS를 추가했다. 기본값은 꺼짐이며 `enable_rds = true`로 켜면 DB 인스턴스, 서브넷 그룹, 파라미터 그룹 3개가 생긴다. (이슈 #24)

| 설정 | `dev` | `demo` |
| --- | --- | --- |
| 삭제 보호 | 꺼짐 | 켜짐 |
| 자동 백업 | 없음 | 7일 |
| 최종 스냅샷 | 생략 | 생성 |

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, AWS 접속 없음):
  - `terraform fmt -check -recursive`, `terraform validate`: 통과
  - `terraform test`: 4개 통과. 꺼진 상태의 plan은 변경 0건, 켠 상태는 `dev`와 `demo` 모두 `3 to add, 0 to change, 0 to destroy`다.
  - 공인 접속 허용, TLS 해제, 암호 직접 입력, 기본값 켜짐, `demo` 삭제 보호 해제를 각각 넣은 복사본은 의도대로 실패했다.
- **실제 RDS는 만들지 않았다.** `INFRA-009`에서 `dev/`를 만든 뒤 켜서 확인한다.
- Terraform CI가 `modules/`도 검사하도록 바꿨다. 모듈 폴더에도 `.terraform.lock.hcl`을 커밋한다.
- 다음 작업자가 알아야 할 점:
  - `shared/` 출력값 `db_subnet_ids`, `security_group_ids["db"]`를 모듈에 넘긴다. 가용 영역은 `aws_region`과 `primary_az_suffix`를 이어 만든다.
  - RDS는 마스터 암호를 7일마다 자동으로 바꾼다. 앱은 마스터 계정이 아니라 별도 DB 사용자로 연결한다. `INFRA-008`의 앱 역할에는 `db_master_secret_arn` 읽기 권한을 주지 않는다.
  - `demo`를 삭제하려면 `deletion_protection`을 먼저 끄고 적용해야 한다. 최종 스냅샷은 삭제 후에도 남아 저장 요금이 나가므로 보관 기한을 정한다.

### INFRA-008 환경 모듈 앱 ASG·모니터링 EC2·경보 (`modules/env_stack/`, `shared/`)

앱 ASG(`t3.micro` · `1·1·3` · `tg-app` 전용), ASG 밖 모니터링 EC2(`t3.small` · AZ A · `tg-grafana` 등록), 서버별 최소 권한 IAM 역할, AL2023 부팅 스크립트 템플릿, CloudWatch 경보를 `modules/env_stack/`에 추가하고 `shared/security_groups.tf`에 `sg-app → sg-monitor` TCP 3100(Loki) 규칙을 보강했다. (이슈 #51 · 관련 #31)

| 구분 | 구성 |
| --- | --- |
| 앱 서버 (`app/main.tf`) | AL2023 x86_64 `t3.micro`, 8GB 암호화 gp3, 1 GiB 스왑, `cpu_credits = "standard"`, IMDSv2(`hop_limit = 2`), 공인 IP 없음, 숫자 Launch Template 버전 고정, `tg-app`만 연결, `Project`·`Environment`·`Role`·`Name` 태그 전파 |
| 모니터링 서버 (`monitoring/main.tf`) | AL2023 x86_64 `t3.small`(AZ A), 16GB 암호화 gp3, 1 GiB 스왑, `cpu_credits = "standard"`, IMDSv2(`hop_limit = 2`), 공인 IP 없음, `tg-grafana`(3000) 등록 |
| 부팅 스크립트 (`app/templates/`, `monitoring/templates/`) | Docker(`json-file` 10m×3) + Docker Compose `v5.8.1`(SHA-256 고정) 설치, IMDSv2로 `EC2_INSTANCE_ID` 조회, `/etc/korus/server.env`(0600, 비비밀) 기록 후 내장 `server-deploy.sh deploy` 실행(`base64gzip` 7.6KB / 7.5KB) |
| IAM 분리 (`app/iam.tf`, `monitoring/iam.tf`) | 공통 `AmazonSSMManagedInstanceCore`. 앱은 `/korus/<환경>/app/*`·`backend_image_digest`·ECR·`<환경>/app/*` 번들·문서 버킷·앱 로그 그룹만 허용(DB 마스터 시크릿·Grafana 비밀값·`ec2:DescribeInstances` 차단). 모니터링은 `ec2:DescribeInstances`·`grafana_admin_password`·`discord_webhook_url`·`<환경>/monitoring/*` 번들·모니터링 로그 그룹만 허용 |
| 경보 (`app/`, `monitoring/`, `rds/`의 `alarms.tf`) | `tg-app`(정상 0개 `breaching`·비정상·5xx), 모니터링 EC2 `StatusCheckFailed`(`breaching`)·CPU 크레딧, `tg-grafana` 정상 0개(`breaching`, `enable_monitor_ingress = false`이면 비활성), `enable_rds = true`일 때 RDS 여유 공간·CPU 크레딧 → 공용 SNS 토픽 |

- 검증 결과 (`Terraform v1.17.3`, `hashicorp/aws v6.75.0`, AWS 접속 없음):
  - `terraform fmt -check -recursive`, `terraform validate`, `./scripts/iac-scan.sh`(TFLint 0건, Trivy HIGH/CRITICAL 0건), `./scripts/tests/deploy-test.sh`: 통과
  - `terraform test`: `shared/` 8개 통과(모의 plan `64 to add, 0 to change, 0 to destroy`), `modules/env_stack/` 23개 통과(이 작업에서 10개 추가; 모의 plan 기본 `31 to add`, `enable_rds = true` & `enable_monitor_ingress = false` `34 to add`, 변경·삭제 0건)
  - 렌더링한 두 부팅 스크립트는 `bash -n`과 ShellCheck를 무경고 통과했고 `amazonlinux:2023` 컨테이너의 `curl 8.21.0`에서 `--retry-all-errors` 지원을 확인했다. 서울 리전(`ap-northeast-2`) 복사본도 테스트를 통과했다.
  - Loki 3100 인터넷 개방, 앱 역할의 Secrets Manager·Grafana 암호 허용, 앱 ASG의 `tg-grafana` 연결, `Role` 태그 누락, IMDSv2 해제(`test`+Trivy), EBS 암호화 해제(`test`+Trivy), 모니터링 상태 경보 `notBreaching` 변경, `enable_monitor_ingress = false` 시 Grafana 경보 잔존, `cpu_credits = "unlimited"` 등 위반 12건의 복사본에서 모두 의도대로 실패했다.
- **실제 AWS에는 만들지 않았다.** `INFRA-009`에서 `dev/`를 만든 뒤 부팅 시간, `LOKI_URL` 로그 수신, 모니터링 중단 시 이메일 경보 수신(이슈 #31)을 확인한다.
- 다음 작업자가 알아야 할 점:
  - `INFRA-009`의 `dev/`·`demo/`는 `shared/` 출력값 `app_subnet_ids`, `security_group_ids["app"]`, `security_group_ids["monitor"]`, `deploy_bucket_name`, `docs_bucket_name`, `backend_repository_url`, `log_group_names`, `alerts_topic_arn`을 모듈에 추가로 넘긴다.
  - `demo/`는 발표 중 의도치 않은 AMI 교체로 모니터링 볼륨이나 서버가 재생성되지 않게 `ami_id`를 고정하고, 필요 시 발표 시간 동안만 `app_min_size = 2`, `app_desired_capacity = 2`로 올린다.
  - 환경을 처음 만들기 전에 `korus-backend` 배포를 한 번 실행해 `current.tar.gz`와 `backend_image_digest`를 기록하고, `grafana_admin_password`·`discord_webhook_url`을 CLI로 넣는다.
  - T3/T4g는 최초 생성 시 `CPUCreditBalance`가 0에서 시작하므로 첫 `dev/` 기동 시 부팅 직후 15분 동안 CPU 크레딧 경보 임계값(현재 5)이 오탐을 내지 않는지 확인한다.
  - `dev/` 삭제 시 모니터링 서버보다 앱 서버가 먼저 내려가면 Grafana 디스코드 알림이 올 수 있으므로 `INFRA-009`에서 삭제 순서를 함께 확인한다(이슈 #31).
  - `env_stack/`은 `nat/`, `alb/`, `rds/`, `app/`, `monitoring/` 하위 모듈을 연결만 한다(이슈 #56). `dev/`와 `demo/`는 하위 모듈이 아니라 `env_stack/`을 호출한다. 서버가 NAT 경로보다 먼저 뜨지 않게 하는 순서는 `nat_route_ids`로 정하므로 `module` 단위 `depends_on`은 걸지 않는다.

### INFRA-010 SSM 배포·롤백 스크립트 (`scripts/`)

`korus-backend`의 배포 워크플로가 실행할 [ssm-deploy.sh](../scripts/ssm-deploy.sh)와 서버 안에서 도는 [server-deploy.sh](../scripts/server-deploy.sh)를 추가했다. (이슈 #45)

```bash
export AWS_REGION=ap-southeast-2 DEPLOY_BUCKET=<배포 버킷>
./scripts/ssm-deploy.sh app dev <버전> sha256:<이미지 다이제스트>
./scripts/ssm-deploy.sh monitoring dev <버전>
```

| 상황 | 결과 |
| --- | --- |
| 정상 | 서버를 한 대씩 배포하고, 모두 성공하면 버전을 기록한다. 새 서버는 기록된 버전으로 시작한다. |
| 새 이미지가 응답하지 않음 | 앱은 교체하기 전에 따로 띄워 보므로 기존 버전이 계속 응답한다. |
| 교체한 뒤 비정상 | 그 서버와 먼저 성공한 서버를 모두 직전 버전으로 되돌린다. 버전은 기록하지 않는다. |
| 켜진 서버가 없음 | 버전만 기록하고 경고를 남긴다. 다음에 만드는 서버가 이 버전으로 시작한다. |

- 검증 결과 (AWS 접속 없음):
  - `./scripts/tests/deploy-test.sh`와 ShellCheck를 통과했다. 스크립트를 일부러 망가뜨린 복사본 10개에서는 모두 테스트가 실패했다.
  - AL2023 컨테이너의 Docker 25.0.18과 Compose v5.8.1에서 `korus-backend`의 `feat/56-server-logs` 이미지와 번들로 배포했다. SSM, S3, Parameter Store는 모의 명령으로 대신했다.
  - 앱을 교체할 때 API가 끊긴 시간은 약 1초였다. 시작하지 못하는 이미지를 배포할 때(요청 468건)와 Alloy가 반복 재시작해 롤백할 때(444건)는 실패한 요청이 없었다.
  - 배포 폴더와 SSM 실행 기록에 비밀값이 남지 않았다. 앱 로그가 Alloy를 거쳐 Loki에 도착했고 Grafana에서 조회됐다.
- **실제 AWS에는 배포하지 않았다.** `INFRA-009` 이후 `dev/`에서 SSM 권한과 실제 서버의 배포 시간을 확인한다.
- 번들 규칙 (`INFRA-011`):
  - 위치는 `s3://<배포 버킷>/<dev|demo>/<app|monitoring>/<버전>.tar.gz`다. 스크립트를 실행하기 전에 올린다.
  - 압축을 풀면 바로 compose 프로젝트 폴더다. 쓸 파일은 최상위 `.env`에 `COMPOSE_FILE`로 적고, 비밀값은 넣지 않는다.
  - 서비스 이름은 앱이 `app`과 `alloy`, 모니터링이 `prometheus`, `grafana`, `loki`여야 한다.
  - Parameter Store의 `/korus/<환경>/app/` 아래 값은 이름을 대문자로 바꿔 넘긴다. 예를 들어 `clova_ocr_secret_key`는 `CLOVA_OCR_SECRET_KEY`가 된다.
- `INFRA-008`에서 할 일:
  - 서버에 `Project=korus`, `Environment=<dev|demo>`, `Role=<app|monitoring>` 태그를 붙인다. 태그가 없으면 켜진 서버가 없는 것으로 보고 버전만 기록한다.
  - 부팅 스크립트가 `/etc/korus/server.env`에 `KORUS_ENV`, `KORUS_ROLE`, `AWS_REGION`, `DOMAIN_NAME`, `DEPLOY_BUCKET`, `EC2_INSTANCE_ID`를 적는다. 앱 서버에는 `BACKEND_REPOSITORY_URL`과 `LOKI_URL`(`http://<모니터링 서버 사설 IP>:3100`)도 적는다. `LOKI_URL`이 틀려도 배포는 성공하므로 Loki에 로그가 오는지 따로 확인한다.
  - Docker를 설치한 뒤 `server-deploy.sh deploy`를 실행한다. 사용자 데이터는 16KB까지라 파일을 `base64gzip`으로 넣는다(압축 후 약 6KB).
  - 앱 역할에는 `/korus/<환경>/app/*`와 `backend_image_digest`, ECR, 배포 버킷의 `<환경>/app/*` 읽기를 준다. 모니터링 역할에는 `grafana_admin_password`, `discord_webhook_url`, 배포 버킷의 `<환경>/monitoring/*` 읽기를 준다.
  - Docker는 컨테이너의 환경 변수를 서버 디스크에 보관하므로 루트 볼륨을 반드시 암호화한다.
  - 환경을 처음 만들기 전에 배포를 한 번 실행해 버전을 기록한다. 기록이 없으면 앱이 뜨지 않아 ASG가 서버를 계속 교체한다.
- `INFRA-005`의 `backend-deploy` 역할에 필요한 권한: `ec2:DescribeInstances`, `ssm:DescribeInstanceInformation`, `ssm:SendCommand`(`AWS-RunShellScript`와 `Project=korus` 태그 서버), `ssm:GetCommandInvocation`, `ssm:PutParameter`(`backend_image_digest`), 배포 버킷 읽기·쓰기, ECR 푸시.
- Actions 로그는 공개된다. 스크립트에 컨테이너 로그나 환경 변수를 출력하는 코드를 넣지 않는다. 배포가 실패하면 Session Manager로 접속해 `docker logs`를 본다.

### INFRA-011 백엔드 모니터링 구성 (1단계)

AWS 없이 만들 수 있는 부분을 `korus-backend`에 먼저 구현했다. FastAPI에 `/metrics`를 추가하고 `monitoring/`에 Prometheus·Grafana 설정과 FastAPI 대시보드를 넣었다. 로컬에서는 `compose.yaml`만 쓰고, 모니터링 서버에서는 `compose.server.yaml`을 함께 쓴다. ([이슈](https://github.com/korus-org/korus-backend/issues/19) · [PR](https://github.com/korus-org/korus-backend/pull/20) · `52419f4`)

- 검증 결과 (로컬 Docker, AWS 접속 없음):
  - `uv run pytest` 3개, `ruff check`, `ruff format --check`: 통과
  - 서버용 설정을 모의 EC2 API에 연결하니 실행 중인 앱 서버 3대만 찾았다. 태그가 없는 서버, 종료된 서버, 모니터링 서버는 제외했고, 서버를 교체하면 새 서버를 자동으로 수집했다.
  - Grafana는 로그인하지 않은 조회, 회원가입, 기본 암호 로그인을 모두 401로 거부했다. ALB가 붙이는 헤더를 넣은 HTTP 요청으로는 로그인과 대시보드 조회가 됐다.
  - 요청이 몰린 상태의 메모리는 Grafana 257 MiB(상한 384 MiB), Prometheus 43 MiB(상한 256 MiB)였다.
- **실제 AWS에는 배포하지 않았다.**
- 다음 작업자가 알아야 할 점:
  - `INFRA-006`은 `tg-app`(8000)과 `tg-grafana`(3000)를 HTTP로 만든다. 두 컨테이너 모두 HTTPS를 받지 않는다.
  - Prometheus는 `Project=korus`와 `Role=app` 태그가 모두 있는 실행 중인 서버만 찾는다. provider의 `default_tags`는 [ASG가 만든 서버에 자동으로 붙지 않으므로](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/default_tags) `INFRA-008`에서 ASG의 `tag` 블록에 두 태그를 넣고 `propagate_at_launch = true`로 설정한다.
  - AL2023 저장소에는 Docker만 있고 Compose가 없다. `INFRA-008`에서 [공식 릴리스](https://github.com/docker/compose/releases)의 실행 파일을 `/usr/local/lib/docker/cli-plugins/docker-compose`에 설치하고 버전과 체크섬을 고정한다. 2.24.4 이상이어야 하며, AL2023 컨테이너의 Docker 25.0.18과 Compose v5.8.1에서 서버용 Prometheus가 실행되는 것을 확인했다.
  - Prometheus 컨테이너가 인스턴스 메타데이터에서 권한과 리전을 읽으므로 IMDSv2 hop limit은 2여야 한다. 두 이미지는 루트 볼륨 8GB 중 약 1.7GB를 쓴다.
  - `INFRA-010`은 `monitoring/` 폴더 전체를 번들로 올리고 `docker compose -f compose.yaml -f compose.server.yaml up -d --remove-orphans --force-recreate`로 배포한다. `--force-recreate`가 없으면 설정 파일의 내용만 바뀐 배포가 반영되지 않는다. 수집한 수치는 볼륨에 남는다.
  - `GRAFANA_ADMIN_PASSWORD`가 없으면 Compose가 실행을 거부한다. Parameter Store의 `grafana_admin_password`를 읽어 환경 변수로 넘긴다.
  - 앱 컨테이너에는 `FORWARDED_ALLOW_IPS=10.42.0.0/16`을 설정한다. 없으면 FastAPI가 주소 끝의 `/`를 맞추는 리다이렉트를 `http://` 주소로 보내는데, ALB는 443만 받으므로 접속이 실패한다.
  - 남은 작업은 아래 2단계 기록에 있다.

### INFRA-011 서버별 로그 수집 구성 (2단계)

앱 서버용 `compose.server.yaml`(FastAPI + Alloy)과 모니터링 서버용 `monitoring/compose.logs.server.yaml`(Loki)을 `korus-backend`에 추가했다. DB를 끈 환경은 `/health/db`가 200과 `{"status":"disabled"}`로 알리고, DB 장애는 503으로 구분한다. ([이슈](https://github.com/korus-org/korus-backend/issues/56) · [PR](https://github.com/korus-org/korus-backend/pull/59) · `1bef85b`)

| 번들 | 넣는 파일 | `.env`의 `COMPOSE_FILE` |
| --- | --- | --- |
| 앱 | `compose.server.yaml`, `monitoring/alloy/server/` | `compose.server.yaml` |
| 모니터링 | `monitoring/` 폴더의 내용 | `compose.yaml:compose.server.yaml:compose.logs.yaml:compose.logs.server.yaml` |

- 검증 결과 (로컬 Docker에서 두 서버를 별도 Compose 프로젝트로 실행, AWS 접속 없음):
  - `uv run pytest` 100개, `ruff check`, `ruff format --check`: 통과
  - Grafana를 거쳐 `request_id`로 로그가 조회됐다. 앱 컨테이너를 지우고 모니터링 구성을 다시 배포한 뒤에도 로그가 남아 있었다.
  - Loki를 꺼 둔 동안의 로그는 다시 켠 뒤 전송됐다. 로그 파일이 교체되는 동안 쓴 5,000줄도 모두 도착했다.
  - 가벼운 부하에서 메모리는 FastAPI 119 MiB(상한 512 MiB), Alloy 50 MiB(상한 192 MiB), Loki 86 MiB(상한 256 MiB)였다.
- **실제 AWS에는 배포하지 않았다.**
- 다음 작업자가 알아야 할 점:
  - 앱 서버의 필수 환경 변수는 `BACKEND_IMAGE`, `CORS_ALLOW_ORIGINS`, `LOKI_URL`(`http://<모니터링 사설 IP>:3100`), `EC2_INSTANCE_ID`다. 하나라도 없으면 Compose가 실행을 거부한다.
  - `INFRA-008`은 `sg-app → sg-monitor` TCP 3100 규칙을 추가하고, 모니터링 서버의 사설 IP를 고정하거나 앱 서버가 부팅할 때 찾을 수 있게 한다. 주소가 바뀌면 앱 서버의 `LOKI_URL`도 다시 넣어야 한다. Loki에는 로그인이 없으므로 3100은 `sg-app`에만 연다.
  - Alloy는 Docker 소켓 대신 `/var/lib/docker/containers`를 읽는다. `INFRA-008`에서 Docker의 데이터 폴더 위치를 바꾸지 않는다.
  - 앱이 켜지다 멈췄을 때의 오류문은 비밀값을 가리지 않은 글이라 Loki로 보내지 않는다. `INFRA-010`의 배포가 실패하면 앱 서버에서 `docker logs korus-app-app-1`로 확인한다.
  - 앱에 환경 변수를 추가하면 `compose.server.yaml`의 `environment`에도 적는다. Parameter Store에만 넣으면 앱에 전달되지 않는다.
  - 남은 작업은 `/ready`, `deploy.yml`과 배포 결과 알림([이슈](https://github.com/korus-org/korus-backend/issues/23)), 실제 배포다. `deploy.yml`에는 `INFRA-004`의 ECR과 버킷, `INFRA-005`의 `backend-deploy` 역할, `INFRA-010`의 배포 스크립트가 필요하다.

### INFRA-011 자동 배포 워크플로 (3단계)

`korus-backend`에 `main` 반영 시 자동 배포하는 워크플로를 추가했다. 배포 결과는 디스코드로 알린다. ([이슈](https://github.com/korus-org/korus-backend/issues/60) · [PR](https://github.com/korus-org/korus-backend/pull/61))

- 이미지를 커밋 SHA 태그로 ECR에 올리고 번들을 올린 뒤 `korus-infra` `main`의 `ssm-deploy.sh`를 실행한다. 이 스크립트의 인자, 번들 규칙, 성공할 때 남기는 `[OK]` 줄을 바꾸면 백엔드의 배포나 알림에 영향이 있다.
- 검증 결과 (AWS 접속 없음):
  - `uv run pytest` 103개와 `actionlint`를 통과했다. 번들만으로 실행할 수 없게 만든 복사본 6개에서는 모두 테스트가 실패했다.
  - 워크플로의 `run` 단계를 모의 AWS로 실행해 27개 항목을 확인했다.
  - 워크플로가 만드는 번들을 AL2023 컨테이너에서 `server-deploy.sh`로 두 번 배포했다. 상태 검사가 통과했고 `request_id` 로그가 Grafana에서 조회됐다.
- **실제 AWS 배포와 GitHub Actions의 배포 실행은 확인하지 않았다.** 지금은 설정 변수가 없어 배포 작업을 건너뛴다.
- `INFRA-005`에서 할 일 (#50):
  - 두 저장소의 OIDC `sub`에는 조직과 저장소의 ID가 붙는다. `korus-backend`의 `main`은 `repo:korus-org@371805748/korus-backend@1505523827:ref:refs/heads/main`이고, `korus-infra`는 `repo:korus-org@371805748/korus-infra@1505512580`으로 시작한다. 이름만 적은 신뢰 정책으로는 역할을 받지 못한다.
  - `backend-deploy` 역할에는 `INFRA-010`에 적은 권한과 `ecr:DescribeImages`가 필요하다. 워크플로는 GitHub Environment를 쓰지 않으므로 신뢰 조건은 `main` 브랜치로 건다.
- 배포 켜기 (`INFRA-005`·`008`·`009` 이후): `korus-backend`에 Variable `DEPLOY_ENVIRONMENT`(`dev` 또는 `demo`)·`AWS_REGION`, Secret `AWS_DEPLOY_ROLE_ARN`·`DEPLOY_BUCKET`·`DEPLOY_DISCORD_WEBHOOK_URL`을 넣는다. 그다음 `develop`을 `main`에 병합하거나 Actions에서 **배포**를 실행한다.
- 남은 작업: 위 설정 입력, 실제 배포 확인, `/ready`. `/ready`는 DB 스키마까지 검사하므로 마이그레이션이 생긴 뒤에 만든다. ALB가 외부에 열지 않는 경로라 위 완료 기준에는 들어가지 않는다.

### INFRA-009 `dev/`·`demo/`와 생성·삭제 워크플로 (#62)

`dev/`와 `demo/`는 state 키만 다르고 같은 `env_stack` 모듈을 쓴다. `dev-env.yml`과 `demo-deploy.yml`은 `env-lifecycle.yml`을 함께 쓴다. 생성 전에 `scripts/check-leftovers.sh`로 다른 환경이 켜져 있는지 확인하고, 삭제 후 같은 스크립트로 남은 자원을 확인한다.

- 확인 결과 (`2027-01-02`):
  - `terraform fmt -check -recursive`, `dev`·`demo`의 `validate`, Trivy, TFLint: 통과
  - 실제 계정 `plan`: `dev`·`demo` 각각 `32 to add, 0 to change, 0 to destroy`
  - `check-leftovers.sh`: `dev`·`demo` 모두 시간당 과금 자원 없음
- **`dev/`는 아직 만들지 않았다.** 워크플로는 `main`에 병합한 뒤에야 실행할 수 있다. `/health` 200, 생성·삭제 시간, 삭제 후 잔여 자원은 첫 생성 때 확인한다.
- `demo/` 생성은 `demo/`가 바뀐 `main` push에서 `DEMO_ENABLED=true`일 때만 한다.
- 야간 종료 결과 알림은 `korus-infra`의 Secret `DEPLOY_DISCORD_WEBHOOK_URL`이 없으면 건너뛴다.
