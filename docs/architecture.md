# KORUS 인프라 아키텍처 설계

> **2026-12-21 단일 EC2 초안 보관용.** 현재 기준은 [ALB·NAT Gateway·RDS를 쓰는 1주 시연 설계](rag-infrastructure.md)입니다. 아래의 월 3만 원 목표, 비용표, 전원 제어와 배포 절차는 단일 서버를 전제로 합니다.

## 1. 목표와 제약

| 항목 | 내용 |
| --- | --- |
| 서비스 | FastAPI 백엔드(RAG)와 React(Vite) 프론트엔드 |
| 프론트 호스팅 | Vercel Hobby |
| 인프라 관리 | Terraform으로 작성·관리하고 GitHub Actions로 배포 |
| 예산 | AWS 청구액 월 3만원 이하 |
| 기간 | 개발 4주(테스트할 때만 켜고 바로 끔), 프로젝트 종료 후 1주 상시 운영 |
| 팀 경험 | API 프로젝트 3~4회. 인프라와 Terraform은 처음 |

비용 계산 전제는 다음과 같습니다.

- 부가세 10%를 포함합니다. 환율은 1,500원/달러로, 2026년 변동 범위(약 1,340~1,560원)의 위쪽 값입니다.
- 한 달은 730시간으로 계산합니다.
- LLM·임베딩 API 비용, 도메인 구입비, 데이터 전송료(소량)는 포함하지 않습니다.
- AWS 크레딧은 없다고 가정합니다.

설계 원칙은 네 가지입니다.

1. 켜 두기만 해도 시간당 과금되는 관리형 리소스(ALB, NAT Gateway, RDS)는 쓰지 않습니다. 이 중 하나만 상시로 켜도 예산을 넘습니다.
2. 서버는 끌 수 있어야 하고, 끄는 것을 잊어도 자동으로 꺼져야 합니다.
3. 팀이 4주 안에 이해하고 고칠 수 있게 서버 1대와 모듈 없는 Terraform으로 단순하게 만듭니다.
4. 레포를 다른 Organization으로 옮겨도 깨지지 않게 합니다. GitHub OIDC와 `github_org` 변수, S3 state, ECR, Parameter Store를 씁니다.

## 2. 아키텍처

```text
브라우저
 ├─ https://app.<도메인> ─▶ Vercel (React + Vite 빌드 결과)
 └─ https://api.<도메인> ─▶ Route 53 ─▶ Elastic IP
                                          │
AWS 서울(ap-northeast-2) ─ VPC: 퍼블릭 서브넷 1개, NAT 없음
  EC2 t4g.small · 보안그룹 80/443만 허용 · SSH 없음(SSM으로 접속)
   └ Docker Compose
      ├ Caddy     Let's Encrypt 자동 HTTPS, 리버스 프록시
      ├ FastAPI   uvicorn
      └ Postgres + pgvector (EBS gp3 20GB)
  ECR(백엔드 이미지) · S3(RAG 원본 문서, 서버 설정 파일)
  Parameter Store(LLM 키 등 비밀값)
  EventBridge Scheduler(매일 03:00 KST 자동 종료) · Budgets(월 $18 알림)

GitHub Actions ──OIDC──▶ 레포별 IAM Role (장기 Access Key 없음)
```

요청은 다음 순서로 처리됩니다.

1. 브라우저가 Vercel에서 React 정적 파일을 받습니다.
2. 화면이 `https://api.<도메인>`을 호출하면 Route 53이 EC2의 고정 IP(EIP)를 알려 줍니다.
3. Caddy가 HTTPS를 처리해 FastAPI로 넘깁니다. FastAPI는 같은 서버의 Postgres(pgvector)에서 문서를 검색하고 LLM API를 호출합니다.

보안 설정은 다음과 같습니다.

- 보안그룹은 80/443만 엽니다. Postgres는 Docker 내부 네트워크에서만 접근할 수 있습니다.
- 서버 접속은 SSM Session Manager로만 합니다. SSH 포트와 키는 없습니다.
- IMDSv2만 허용하고, EBS는 암호화합니다.
- GitHub Actions는 OIDC로 짧은 수명의 자격 증명만 받습니다.

## 3. 구성 요소와 선택 이유

| 영역 | 선택 | 이유 |
| --- | --- | --- |
| 리전 | 서울 ap-northeast-2 | 데모 응답 속도 |
| 컴퓨트 | EC2 t4g.small (arm64, 2 vCPU, 2 GiB) | FastAPI와 Postgres를 함께 돌리려면 2 GiB가 필요합니다. t3.small($0.026/h), t8i.small($0.0312/h)보다 쌉니다 |
| 실행 방식 | Docker Compose | 로컬 개발과 같은 파일로 실행합니다 |
| HTTPS | Caddy + Let's Encrypt | 인증서 발급과 갱신이 무료이고 자동입니다. ACM 무료 인증서는 ALB·CloudFront 같은 AWS 서비스에 붙이는 용도입니다 |
| DB·벡터 | Postgres + pgvector 컨테이너 | 추가 비용이 없습니다. 원본 문서가 S3에 있어 벡터는 다시 만들 수 있습니다 |
| 네트워크 | VPC, 퍼블릭 서브넷 1개 | NAT 없이 인터넷과 AWS API에 접근합니다 |
| 이미지 | ECR | 레포를 옮겨도 이미지 주소가 바뀌지 않습니다 |
| 비밀값 | SSM Parameter Store (SecureString) | 표준 파라미터는 무료입니다 |
| 파일 저장 | S3 | RAG 원본 문서와 서버 설정 파일을 둡니다 |
| DNS | Route 53 | Terraform으로 레코드를 관리합니다 |
| 자동 종료 | EventBridge Scheduler | 매일 03:00(KST)에 EC2를 멈춥니다. 호출이 월 30회라 비용은 사실상 0입니다 |
| 예산 알림 | AWS Budgets | 알림만 쓰는 예산은 무료입니다 |

### 검토했지만 뺀 것

서울 리전에서 한 달 내내 켜 둔 기준입니다. 원화는 부가세 포함 금액입니다.

| 구성 요소 | 월 달러 | 월 원화 | 대신 쓰는 것 |
| --- | ---: | ---: | --- |
| NAT Gateway (퍼블릭 IP 1개 포함) | $46.72 | 77,088원 | 퍼블릭 서브넷 + 보안그룹 |
| ALB (퍼블릭 IP 2개 포함) | $23.73 | 39,146원 | Caddy |
| RDS db.t4g.micro + gp3 20GB | $20.87 | 34,436원 | Postgres 컨테이너 |
| Fargate ARM 0.5 vCPU / 1 GB | $16.58 | 27,360원 | EC2 + Docker Compose |
| Interface VPC Endpoint 1개 | $9.49 | 15,659원 | 퍼블릭 경로로 AWS API 호출 |
| Secrets Manager 비밀 1개 | $0.40 | 660원 | Parameter Store |

ALB, NAT, RDS, Fargate를 함께 쓰는 흔한 구성을 한 달 내내 켜면 178,855원입니다. 이 설계를 한 달 내내 켜 둔 35,158원의 5.1배입니다.

Lambda와 API Gateway도 검토했습니다. HTTP API에는 요청당 30초 제한이 있고 스트리밍 응답을 구성하기 어렵습니다. 수십 초 걸리는 RAG 답변 생성에는 맞지 않아 뺐습니다.

## 4. 비용

### 시나리오별 월 요금 (t4g.small)

달러는 부가세 전, 원화는 부가세 포함 금액입니다.

| 시나리오 | 켜진 시간 | 달러 | 원화 |
| --- | ---: | ---: | ---: |
| 계속 꺼 둔 달 | 0h | $6.12 | 10,105원 |
| 개발 달 (하루 4시간 × 30일) | 120h | $8.62 | 14,223원 |
| 상시 1주 + 나머지 23일 하루 4시간 | 260h | $11.53 | 19,028원 |
| 상시 1주 + 나머지 23일 하루 8시간 | 352h | $13.45 | 22,185원 |
| 한 달 내내 켜 둠 | 730h | $21.31 | **35,158원 (초과)** |

- **꺼 둬도 고정비가 나갑니다.** EIP $3.65, EBS $1.82, 호스팅 존 $0.50, ECR·S3 $0.15를 더해 월 $6.12(10,105원)입니다.
- 켜 둔 1시간은 약 34원이고, 상시 1주는 5,766원입니다.
- 3만원을 넘기려면 한 달에 580시간(24.2일) 넘게 켜 둬야 합니다.

### 인스턴스 크기별 비교

| 타입 | 메모리 | 시간당 | 상시 1주 포함 달 (260h) | 한 달 내내 (730h) | 3만원 도달 |
| --- | --- | ---: | ---: | ---: | --- |
| t4g.micro | 1 GiB | $0.0104 | 14,566원 | 22,631원 | 1,159시간 (한 달 내내 켜도 넘지 않음) |
| t4g.small | 2 GiB | $0.0208 | 19,028원 | 35,158원 | 580시간 (24.2일) |
| t4g.medium | 4 GiB | $0.0416 | 27,951원 | 60,212원 | 290시간 (12.1일) |

t4g.medium은 임베딩 모델을 서버에서 직접 돌릴 때만 필요합니다. 상시 1주가 들어간 달도 예산에 빠듯해서 추천하지 않습니다.

### 비용 안전장치

1. **매일 03:00 자동 종료**(`auto_stop_enabled = true`): 상시 운영 주간에만 `false`로 바꿉니다.
2. **`cpu_credits = "standard"`**: T4g의 기본값인 Unlimited 모드는 CPU를 오래 쓰면 추가 요금이 붙습니다.
3. **Budgets 월 $18**(30,000 ÷ 1.1 ÷ 1,500 = $18.18): 실제 사용액이 50%·80%를 넘거나 예측액이 100%를 넘으면 이메일을 보냅니다. 청구 데이터가 늦게 반영되므로 비용을 실제로 막는 장치는 자동 종료입니다.
4. **종료 후 정리**: 모든 리소스를 지우고 다음 달 청구서가 0원인지 확인합니다. 순서는 [8. 일정](#8-일정)에 있습니다.

## 5. 운영

### 켜고 끄기

- 켜고 끌 때는 korus-infra의 `power` 워크플로를 수동으로 실행합니다(on/off). 팀원은 AWS 계정 없이 GitHub에서 켤 수 있습니다.
- 켜면 1~2분 뒤 접속할 수 있습니다. 테스트가 끝나면 바로 끄고, 잊어도 03:00에 자동으로 꺼집니다.
- 개발 중에는 stop만 하고 destroy는 하지 않습니다. 다시 만들 때마다 DB가 지워지고 Let's Encrypt 발급 제한(같은 도메인 주 5회)에 걸립니다.
- Terraform은 서버의 켜짐/꺼짐 상태를 관리하지 않습니다. 껐다 켜도 plan에 변경 사항이 생기지 않습니다.

### 부팅 순서

부팅할 때마다 systemd 서비스가 다음 순서로 실행합니다.

1. Parameter Store의 `/korus/prod/*` 값으로 `/opt/korus/.env`를 만듭니다(권한 600).
2. S3에서 `compose.yaml`과 `Caddyfile`을 받습니다.
3. ECR에 로그인한 뒤 `docker compose pull`과 `docker compose up -d`를 실행합니다.

서버 설정 파일은 Terraform이 S3에 올립니다. 설정을 바꿔도 인스턴스를 다시 만들 필요가 없습니다.

### 개발 흐름

- 백엔드는 로컬에서 같은 compose 파일로 실행하고, 프론트는 `vite dev`로 개발합니다. AWS 서버는 통합 확인할 때만 켭니다.
- 백엔드 CORS 허용 출처는 `https://app.<도메인>`과 `http://localhost:5173`입니다.

## 6. CI/CD

| 레포 | PR | main 머지 | AWS 권한 (OIDC 역할) |
| --- | --- | --- | --- |
| korus-infra | fmt·validate·plan 결과 코멘트 | production 환경 승인 후 apply | `infra-plan`(읽기 전용), `infra-apply`(관리자) |
| korus-infra (`power`) | — | 수동 실행 on/off | `power`: 해당 EC2 start/stop만 |
| korus-backend | lint·test·이미지 빌드 | arm64 이미지를 ECR에 push한 뒤 서버가 켜져 있으면 SSM Run Command로 재기동 | `backend-deploy`: ECR push, 해당 EC2에 SendCommand |
| korus-frontend | lint·build | `vercel pull` → `vercel build --prod` → `vercel deploy --prebuilt --prod` | 없음 (Vercel 토큰 사용) |

- IAM 역할의 신뢰 정책은 `repo:${var.github_org}/<레포>:...` 조건을 씁니다. 레포를 옮기면 tfvars 한 줄만 바꾸면 됩니다.
- `infra-apply`는 korus-infra의 production 환경에서만 받을 수 있게 제한합니다.
- GitHub에는 Repository Variables로 `AWS_ROLE_ARN`, `AWS_REGION`만 둡니다. 예외로, Vercel CLI 배포와 vercel provider에는 토큰이 필요해서 `VERCEL_TOKEN`을 Repository Secret으로 둡니다(korus-frontend, korus-infra).
- 백엔드 이미지는 `ubuntu-24.04-arm` 러너에서 빌드합니다. 공개 레포에서는 무료이고 t4g와 같은 arm64 아키텍처입니다.
- 배포할 때 서버가 꺼져 있으면 재기동 단계를 건너뜁니다. 다음 부팅 때 최신 이미지를 받습니다.
- Vercel Hobby가 막는 것은 GitHub Organization의 비공개 레포입니다. 우리 레포는 공개라 해당되지 않습니다. 다만 Git 연동은 커밋 작성자 때문에 배포가 막힌 사례가 있어 Actions + CLI로 배포합니다.

## 7. Terraform 구조

```text
korus-infra/
├── bootstrap/        처음 한 번 로컬에서 apply
│   └── main.tf       state 버킷, GitHub OIDC Provider, Route 53 호스팅 존
└── live/             실제 인프라 (S3 backend, use_lockfile = true)
    ├── network.tf    VPC, 퍼블릭 서브넷, IGW, 라우팅
    ├── compute.tf    보안그룹, EC2, EIP, 인스턴스 역할
    ├── registry.tf   ECR, 최근 이미지 10개만 남기는 수명주기 정책
    ├── storage.tf    RAG 문서와 서버 설정용 S3
    ├── dns.tf        api → EIP, app → Vercel
    ├── iam_ci.tf     OIDC 역할: infra-plan, infra-apply, backend-deploy, power
    ├── scheduler.tf  매일 03:00 자동 종료
    ├── budget.tf     월 $18 알림
    └── vercel.tf     Vercel 프로젝트, 도메인, VITE_API_BASE_URL
```

원칙은 다음과 같습니다.

- bootstrap은 로컬 state로 한 번 apply한 뒤 `terraform init -migrate-state`로 state를 S3로 옮깁니다.
- 호스팅 존은 bootstrap에 둡니다. live를 destroy해도 도메인 NS 위임이 유지됩니다.
- 커뮤니티 모듈 없이 리소스를 직접 작성합니다. plan에서 무엇이 생기는지 그대로 보이고, NAT 같은 비싼 리소스가 옵션 하나로 함께 생기지 않습니다.
- LLM 키 같은 비밀값은 사람이 CLI로 Parameter Store에 넣습니다. Terraform은 읽기 권한만 만들어서 state에 비밀값이 남지 않습니다.
- 공개 레포라서 `budget_alert_email` 같은 개인 정보는 tfvars에 쓰지 않고 `TF_VAR_` 환경 변수로 넣습니다.
- `.terraform/`, `*.tfstate*`, `.DS_Store`는 커밋하지 않습니다. `.terraform.lock.hcl`은 커밋합니다.
- plan에서 `aws_instance`가 교체(`-/+`)로 나오면 apply하지 않고 원인을 확인합니다. 교체되면 DB가 지워집니다.

### 구현할 때 조심할 것

- EC2에 `lifecycle { ignore_changes = [ami] }`를 넣습니다. 그렇지 않으면 최신 AMI 조회값이 바뀔 때마다 EC2가 교체됩니다.
- IMDSv2 `http_put_response_hop_limit = 2`로 설정합니다. 컨테이너가 인스턴스 역할로 S3와 Parameter Store를 읽으려면 필요합니다.
- 루트 볼륨은 gp3 20GB로 암호화하고, Docker 로그 크기를 제한합니다.
- Caddy는 DNS가 EIP를 가리켜야 인증서를 받을 수 있습니다. 첫 부팅 때 인증서 발급에 실패하면 DNS 전파를 기다린 뒤 재시작합니다.
- `VITE_API_BASE_URL`은 빌드할 때 코드에 들어갑니다. API 주소가 바뀌면 프론트를 다시 배포합니다.
- EIP는 서버를 꺼도 월 $3.65가 나갑니다. 프로젝트가 끝나면 반드시 destroy합니다.

## 8. 일정

| 시기 | 인프라 작업 | 완료 기준 |
| --- | --- | --- |
| 1주차 | bootstrap, live 1차 (VPC·EC2·Caddy·DNS·Vercel) | 더미 React 화면에 `https://api.<도메인>/health` 응답이 표시됨 |
| 2주차 | CI/CD 3종, `power` 워크플로, 자동 종료, 예산 알림 | main에 머지하면 세 레포가 자동 배포됨 |
| 3주차 | RAG 지원 (문서 버킷, LLM 키, pgvector) | 배포 환경에서 RAG 응답 확인 |
| 4주차 | 인프라 변경 동결, 장애 대응 메모, 발표 자료 | 배포 환경에서 발표 리허설 |
| 종료 후 1주 | `auto_stop_enabled = false`로 상시 운영한 뒤 정리 | 다음 달 청구서 0원 |

종료할 때는 다음 순서로 정리합니다.

1. live를 destroy합니다.
2. bootstrap의 호스팅 존과 state 버킷을 정리합니다.
3. 도메인을 계속 쓰지 않는다면 자동 갱신을 끕니다.
4. Billing 콘솔에서 과금 중인 리소스가 없는지 확인합니다.

## 9. 미정 사항

| 항목 | 선택지 | 추천 | 영향 |
| --- | --- | --- | --- |
| 도메인 | 보유 도메인 / Route 53에서 구매 / 외부에서 구매 후 위임 | Route 53에서 구매 | 1주차 첫날부터 필요합니다. 구입비는 구매한 달에 한 번 청구됩니다 |
| LLM·임베딩 | 외부 API / Bedrock / 서버에서 직접 실행 | 외부 API | 서버에서 실행하면 t4g.medium이 필요합니다. Bedrock 요금은 AWS 청구서에 함께 나옵니다 |
| AWS 계정 | 기존 계정 / 팀용 새 계정 | 결정 필요 | 새 계정은 최대 $200 크레딧(6개월)을 받습니다. 이 설계는 크레딧 없이도 예산을 지킵니다 |
| 계산 전제 확인 | 3만원에 부가세 포함 여부, 기간(개발 4주 + 상시 1주) | — | 요금표 수치가 달라집니다 |

## 부록 A. 서울 리전 단가

AWS Price List API로 2026-12-21에 조회한 온디맨드 가격입니다.

| 항목 | 단가 |
| --- | --- |
| EC2 t4g.micro / t4g.small / t4g.medium | $0.0104 / $0.0208 / $0.0416 per hour |
| EC2 t3.small / t8i.small (참고, T9g는 서울 가격 없음) | $0.026 / $0.0312 per hour |
| 퍼블릭 IPv4 (EIP 포함, 사용 중·유휴 동일) | $0.005 per hour |
| EBS gp3 | $0.0912 per GB-month |
| Route 53 호스팅 존 | $0.50 per month |
| ECR 저장 | $0.10 per GB-month |
| S3 Standard (첫 50TB) | $0.025 per GB-month |
| NAT Gateway | $0.059 per hour + $0.059 per GB |
| ALB | $0.0225 per hour + $0.008 per LCU-hour |
| RDS PostgreSQL db.t4g.micro Single-AZ | $0.025 per hour, gp3 스토리지 $0.131 per GB-month |
| Fargate ARM | vCPU $0.03725 per hour, 메모리 $0.00409 per GB-hour |
| Interface VPC Endpoint | $0.013 per hour |
| Secrets Manager | $0.40 per secret-month |

계산에 쓴 용량은 EBS 20GB, ECR 1GB, S3 2GB입니다.

## 부록 B. 참고 자료

- [Vercel: Deploying Git repositories](https://vercel.com/docs/deployments/git) — Hobby의 Organization 비공개 레포 제약, 커밋 작성자 규칙
- [Vercel for GitHub](https://vercel.com/docs/git/vercel-for-github) — GitHub Actions와 `vercel deploy --prebuilt` 배포
- [GitHub: arm64 hosted runners for public repositories GA](https://github.blog/changelog/2025-08-07-arm64-hosted-runners-for-public-repositories-are-now-generally-available/)
- [AWS: Unlimited mode concepts for burstable instances](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/burstable-performance-instances-unlimited-mode-concepts.html) — T4g 기본값이 Unlimited라는 근거
- [USD/KRW 환율 추이](https://www.exchange-rates.org/Rate/USD/KRW)
