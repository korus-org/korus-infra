# KORUS Infrastructure (`korus-infra`)

![Terraform](https://img.shields.io/badge/Terraform-%3E%3D1.10-844FBA?logo=terraform&logoColor=white)
![AWS](https://img.shields.io/badge/AWS-VPC%20%C2%B7%20ALB%20%C2%B7%20ASG%20%C2%B7%20RDS-232F3E?logo=amazonwebservices&logoColor=white)
![Monitoring](https://img.shields.io/badge/Monitoring-Prometheus%20%C2%B7%20Grafana%20%C2%B7%20Loki%20%C2%B7%20Alloy-E6522C?logo=grafana&logoColor=white)
![IaC Security](https://img.shields.io/badge/IaC%20Security-Trivy%20IaC%20%C2%B7%20TFLint-1904DA?logo=aquasecurity&logoColor=white)
![Frontend](https://img.shields.io/badge/Frontend-Vercel-000000?logo=vercel&logoColor=white)
![CI/CD](https://img.shields.io/badge/Auth-GitHub%20OIDC-2088FF?logo=githubactions&logoColor=white)

**KORUS** 프로젝트의 클라우드 인프라(Terraform IaC), 3종 커스텀 도메인 라우팅, 앱 서버(`FastAPI + Alloy`)와 전용 모니터링 서버(`Prometheus + Grafana + Loki`)의 자동 배포 및 IaC 보안 검증 체계를 관리하는 저장소입니다.

본격적인 비즈니스(RAG) API 개발에 앞서 **3개 저장소(`korus-infra` · `korus-backend` · `korus-frontend`) 분리 환경**에서 커스텀 도메인(HTTPS), 자동 배포, 실시간 모니터링 대시보드, 일일 비용 통제 파이프라인까지 선행 구축합니다.

---

## 🌐 서비스 엔드포인트 구성 (3종 커스텀 도메인)

단일 와일드카드 ACM 인증서(`*.<domain>`)와 단일 ALB의 **호스트 기반 라우팅(Host-based Routing)** 을 사용해 추가 로드밸런서 비용 없이 세 도메인을 분리 운영합니다.

| 도메인 | 대상 | 연결 경로 | 접근 정책 |
| :--- | :--- | :--- | :--- |
| `https://www.<domain>` (루트는 `www`로 이동) | **React 프론트엔드** | Route 53 ─▶ **Vercel CDN** | 전체 공개 (HTTPS) |
| `https://api.<domain>` | **FastAPI 백엔드** | Route 53 ─▶ **ALB (443)** ─▶ `tg-app` (`:8000`) | `/health` · `/health/db` · API 허용, **`/metrics` 외부 `403` 차단** |
| `https://monitor.<domain>` | **Grafana 대시보드** | Route 53 ─▶ **ALB (443)** ─▶ `tg-grafana` (`:3000`) | 관리자 로그인 필수 (익명·회원가입 비활성, `Prometheus :9090` · `Loki :3100` 외부 미노출) |

---

## 🏗️ 전체 시스템 아키텍처

![프라이빗 서브넷과 SG 체이닝을 보여 주는 KORUS 인프라 아키텍처](docs/images/korus-architecture.svg)

설계 기준 다이어그램이며 Terraform 구현 전입니다. 발표 자료에는 [PNG 파일](docs/images/korus-architecture.png)을 씁니다. (`Alloy → Loki` 실시간 로그 수집과 `Trivy IaC · TFLint` 보안 검증까지 포함된 상세 경로는 아래 흐름도를 참고하세요.)

<details>
<summary>Mermaid 상세 흐름도 (배포·관측 경로 포함)</summary>

```mermaid
flowchart TB
    subgraph clients["사용자 및 배포 파이프라인"]
        browser["사용자 브라우저"]
        operator["운영자 (IAM + MFA)"]
        gha["GitHub Actions (3 Repos)"]
    end

    discord["Discord 팀 채널 (#서버-알림 · #배포-알림)"]

    subgraph edge_ext["프론트엔드 & DNS"]
        r53["Route 53 + ACM (*.domain)"]
        vercel["Vercel (www.domain · React + Vite)"]
    end

    subgraph aws_vpc["AWS VPC (10.42.0.0/16 · 2 AZ: A + C)"]
        subgraph pub_net["Public Subnets (10.42.0.0/24 · 10.42.1.0/24)"]
            alb["Public ALB (HTTPS 443 · sg-alb)"]
            nat["NAT Gateway (AZ A · EIP 1개)"]
        end

        subgraph app_net["Private App Subnets (10.42.10.0/24 · 10.42.11.0/24)"]
            subgraph asg["Auto Scaling Group (t3.micro · 1~3대 · sg-app)"]
                fastapi["FastAPI 컨테이너 (:8000)"]
                alloy["Grafana Alloy (Docker JSON 로그 수집)"]
            end
            subgraph monhost["모니터링 EC2 (t3.small · 1대 · sg-monitor)"]
                prom["Prometheus (:9090 내부 전용)"]
                loki["Loki (:3100 · sg-app 수신 전용)"]
                graf["Grafana (:3000 · 메트릭 + 로그 + 알림)"]
            end
        end

        subgraph db_net["Isolated DB Subnets (10.42.20.0/24 · 10.42.21.0/24)"]
            rds[("RDS PostgreSQL 16 + pgvector (db.t4g.micro · sg-db · enable_rds 토글)")]
        end

        s3ep["S3 Gateway Endpoint (NAT 우회)"]
    end

    subgraph aws_mgmt["AWS 관리형 저장소 · 보안 · 관측"]
        ecr["Amazon ECR (백엔드 이미지)"]
        s3[("Private S3 (State · 배포 번들 · 원본 문서)")]
        ssm["SSM Parameter Store & Session Manager"]
        cw["CloudWatch Logs · Alarms · SNS · Budgets"]
    end

    browser -->|"https://www.domain"| vercel
    browser -->|"https://api.domain / monitor.domain"| r53
    r53 --> alb
    alb -->|"api.domain (:8000)"| fastapi
    alb -->|"monitor.domain (:3000)"| graf
    prom -->|"내부 스크레이프 (/metrics)"| fastapi
    alloy -->|"JSON 로그 푸시 (HTTP 3100)"| loki
    graf -->|"메트릭 조회 (:9090)"| prom
    graf -->|"로그 조회 (:3100)"| loki
    fastapi -->|"TLS 5432 (verify-full)"| rds
    fastapi -->|"HTTPS 443"| s3ep
    s3ep --> s3
    asg -->|"외부 LLM API · ECR API · SSM"| nat
    monhost -->|"이미지 · AWS API · SSM"| nat
    operator -->|"SSH 22 없음 (SSM 접속)"| ssm
    ssm -->|"Run Command 배포 / 터널"| asg
    ssm -->|"Run Command 배포 / 터널"| monhost
    gha -->|"OIDC 단기 자격 증명"| ecr
    gha -->|"OIDC 배포 트리거"| ssm
    graf -->|"장애·복구 알림 (웹훅 · NAT 경유)"| discord
    gha -->|"배포 성공·실패 알림 (웹훅)"| discord
    asg --> cw
    monhost --> cw

    classDef client fill:#f3f4f6,stroke:#4b5563,color:#111827
    classDef edge fill:#dbeafe,stroke:#2563eb,color:#1e3a8a
    classDef compute fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef storage fill:#fef3c7,stroke:#d97706,color:#78350f
    classDef sec fill:#fae8ff,stroke:#9333ea,color:#581c87

    class browser,operator,gha,discord client
    class r53,vercel,alb,nat edge
    class fastapi,alloy,prom,loki,graf compute
    class rds,s3,ecr,s3ep storage
    class ssm,cw sec
```

</details>

---

## 🔒 네트워크 계층 격리와 보안 그룹(SG) 체이닝

IP 대역(CIDR)이 아닌 **직전 단계의 보안 그룹 ID만 참조**해 인스턴스가 오토스케일링으로 교체되어도 최소 권한 경계가 흔들리지 않습니다. 모든 보안 그룹에서 기본 전체 송신(`0.0.0.0/0`) 규칙과 SSH(`22`) 포트를 제거합니다.

```mermaid
flowchart LR
    inet["인터넷 (HTTPS 443)"] -->|"TCP 443"| sgalb["sg-alb (Public ALB)"]
    sgalb -->|"api.domain → TCP 8000"| sgapp["sg-app (Private EC2 ASG)"]
    sgalb -->|"monitor.domain → TCP 3000"| sgmon["sg-monitor (Private 모니터링 EC2)"]
    sgmon -->|"/metrics 수집 · TCP 8000"| sgapp
    sgapp -->|"Alloy 로그 전송 · TCP 3100"| sgmon
    sgmon -->|"TCP 443 (NAT)"| out
    sgapp -->|"TCP 5432 (TLS)"| sgdb["sg-db (Isolated RDS)"]
    sgapp -->|"TCP 443 (NAT / S3 Endpoint)"| out["AWS API · 외부 LLM API · Discord"]

    classDef pub fill:#dbeafe,stroke:#2563eb,color:#1e3a8a
    classDef app fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef db fill:#fee2e2,stroke:#dc2626,color:#7f1d1d

    class sgalb pub
    class sgapp,sgmon app
    class sgdb db
```

* **서브넷 3계층 분리**: `DB` 서브넷 라우팅 테이블에는 인터넷·NAT 경로 자체를 두지 않아 외부 유출 경로를 원천 차단합니다.
* **모니터링 서버 분리 (`Prometheus + Grafana + Loki`)**: 관측 스택을 앱 ASG 밖의 전용 `t3.small` 서버에 두고 각 앱 서버의 `Alloy`가 JSON 로그를 `:3100`으로 밀어 넣습니다. Grafana·Loki 부하가 앱 서버 교체로 번지지 않으며, ASG가 앱 서버를 축소·교체해도 종료된 서버의 메트릭과 `request_id` 로그가 한곳에 보존됩니다.
* **SSH 키 제로**: 배스천 호스트나 `.pem` 키 없이 **AWS SSM Session Manager**와 **SSM Run Command**로만 접근·배포합니다.
* **비밀값 격리**: Terraform State에 비밀번호나 API 키가 남지 않도록 비밀값 본문은 CLI로 `SSM Parameter Store (SecureString)`에 주입하고, RDS 마스터 시크릿(`Secrets Manager`)은 앱 EC2 역할에서 조회할 수 없게 분리합니다.

---

## ⏱️ 비용 통제를 위한 4단계 Terraform State 분리

켜 두기만 해도 시간당 요금이 나가는 리소스(`ALB`, `NAT Gateway`, `EC2`, `RDS`)를 일일 개발 상태(`dev/`)로 격리해, **개발 기간에는 코딩 시간에만 띄우고 당일 `destroy`** 합니다.

```mermaid
flowchart LR
    B["1. bootstrap/ (계정 공용) — State S3 · OIDC · Budgets"] --> S["2. shared/ (35일 유지) — VPC · SG · Route 53/ACM · S3 · ECR · SSM"]
    S --> D["3. dev/ (일일 생성·삭제) — NAT+EIP · ALB · 앱 ASG · 모니터링 EC2 · RDS(off)"]
    S --> M["4. demo/ (발표 7일 연속) — 동일 모듈 · 별도 State · 삭제 보호/백업"]

    classDef perm fill:#e0e7ff,stroke:#4f46e5,color:#1e1b4b
    classDef shared fill:#dcfce7,stroke:#16a34a,color:#14532d
    classDef ephem fill:#fef3c7,stroke:#d97706,color:#78350f
    classDef prod fill:#fce7f3,stroke:#db2777,color:#831843

    class B perm
    class S shared
    class D ephem
    class M prod
```

---

## 🔄 3-Repository 역할 분담 및 자동 배포 흐름

세 저장소는 GitHub 상에서 서로를 직접 참조(Submodule, Cross-repo PAT)하지 않고 **AWS 리소스(ECR, S3, SSM)를 매개로 느슨하게 결합**되어 있으며, `var.github_org` 변수 하나로 Organization 이전에 대응합니다.

| 저장소 | PR 검증 (CI) | `main` 반영 (CD) | 인증 수단 |
| :--- | :--- | :--- | :--- |
| **`korus-infra`** | `terraform fmt · validate · test` + **`TFLint` · `Trivy IaC` 보안 스캔** + `plan` 코멘트 | `shared/` 반영 및 `dev/` · `demo/` 환경 워크플로 제어 | GitHub OIDC (`infra-plan`, `infra-*-apply`) |
| **`korus-backend`** | Lint · Test · Docker 빌드 검사 | `FastAPI` 이미지 **ECR 푸시** + `Alloy` · `Prometheus/Grafana/Loki` 번들 반영 → **SSM Run Command로 앱·모니터링 서버별 배포 및 실패 시 자동 롤백** | GitHub OIDC (`backend-deploy`) |
| **`korus-frontend`** | Prettier · `oxlint` · Vitest · Vite 빌드 | `vercel build --prod` → `vercel deploy --prebuilt --prod` (`www.<domain>`) | `VERCEL_TOKEN` (Repo Secret) |

팀 디스코드로 보내는 알림은 두 가지이며, 채널과 웹훅을 나눕니다.

| 알림 | 보내는 곳 | 시점 | 웹훅 주소 보관 |
| :--- | :--- | :--- | :--- |
| **배포 결과** (`#배포-알림`) | `korus-backend`의 GitHub Actions | 배포와 헬스 체크가 끝나 성공·실패가 정해졌을 때 | GitHub Actions Secret |
| **서버 장애** (`#서버-알림`) | 모니터링 EC2의 Grafana | 알림 조건에 걸렸을 때와 복구됐을 때 | Parameter Store `SecureString` |

모니터링 EC2 자체가 멈추면 Grafana도 알림을 보낼 수 없으므로 CloudWatch 경보를 SNS 이메일로 받습니다.

---

## 📂 디렉터리 구조 (목표)

```text
korus-infra/
├── bootstrap/             # [INFRA-002] 원격 State S3, GitHub OIDC Provider, AWS Budgets
├── shared/                # [INFRA-003~005] VPC, SG 체이닝, Route 53/ACM, S3, ECR, SSM, OIDC 역할
├── modules/
│   └── env_stack/         # [INFRA-006~008] dev·demo 공통 모듈. 아래 하위 모듈을 연결
│       ├── nat/           # NAT Gateway, 앱 서브넷의 인터넷 경로
│       ├── alb/           # ALB, 호스트·경로 라우팅, DNS Alias
│       ├── rds/           # RDS (기본 꺼짐)와 경보
│       ├── app/           # 앱 ASG, IAM 역할, 부팅 스크립트, 경보
│       └── monitoring/    # 모니터링 EC2, IAM 역할, 부팅 스크립트, 경보
├── dev/                   # [INFRA-009] 일일 생성·삭제 개발 환경 루트 상태
├── demo/                  # [INFRA-009] 발표 7일 연속 운영 환경 루트 상태 (삭제 보호)
├── scripts/               # [INFRA-001, 009, 010] 사전 점검, 잔여 과금 리소스 확인, SSM 배포·롤백 스크립트
└── docs/
    ├── rag-infrastructure.md  # 확정 인프라 상세 설계 및 35일 비용 산식
    ├── local-llm-tailscale.md # [추후 작업] 개인 PC 로컬 LLM 제한 연동 설계
    ├── infra-tasks.md         # 작업 코드별(INFRA-001 ~ 013) 구현 작업표 및 인계 기록
    ├── architecture.md        # [보관] 초기 단일 EC2 초안 비교용
    └── rag-ec2-draft.md       # [보관] EC2 자체 DB/프록시 안 비교용
```

---

## 📚 문서 안내

* **[상세 인프라 설계서 (`docs/rag-infrastructure.md`)](./docs/rag-infrastructure.md)**: 서브넷·SG 설계 근거, 데이터·모델 경계, 35일 비용 산식, 일일 운영 및 리허설 기준
* **[로컬 LLM 제한 연동 설계 (`docs/local-llm-tailscale.md`)](./docs/local-llm-tailscale.md)**: 추후 작업. 개인 PC의 Ollama를 Tailscale로 연결하는 구성, 모델 선택, 제한 조건, API 폴백
* **[구현 작업표 (`docs/infra-tasks.md`)](./docs/infra-tasks.md)**: `INFRA-001` ~ `INFRA-013` 작업 코드별 산출물, 완료 기준, 에이전트 인계 기록
* **[기여 및 브랜치 규칙 (`CONTRIBUTING.md`)](./CONTRIBUTING.md)**: 이슈, 브랜치, 커밋, PR 컨벤션
