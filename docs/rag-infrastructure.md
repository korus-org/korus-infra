# KORUS RAG 인프라 설계

2026-12-22 · [이슈 #10](https://github.com/korus-org/korus-infra/issues/10) · Terraform 구현 전

**4주간 매일 1~2시간 개발하고 당일 환경을 삭제한다. 발표 전후로는 총 7일(168시간) 연속 운영한다.** 개발 환경의 생성·삭제에 하루 30분을 추가로 잡았다.

시드니 기준 35일 예상액은 **약 6.4만~7.2만 원**이다. 서울로 옮기면 약 6.3만~7.0만 원이다. 이전의 월 3만 원 목표보다 시연 주간의 연속 운영을 우선한다.

| 결정 | 적용 기준 |
| --- | --- |
| 일정 | 개발용 Terraform 환경은 매일 사용 후 `destroy`한다. 시연 환경은 별도 상태로 분리해 7일 동안 야간 종료와 일일 삭제를 적용하지 않는다. |
| EC2 | 스터디의 `t3.small`에서 **`t3.micro`(x86_64, 1 GiB) 1대**로 줄인다. 부하에 따라 앱은 총 3대까지 확장한다. |
| 모니터링 | Prometheus·Grafana·Loki는 앱 ASG 밖의 **전용 `t3.small`(2 GiB) 1대**에서 실행하고, 각 앱 서버(`t3.micro`)의 `Alloy`가 Docker JSON 로그를 Loki(`:3100`)로 전송한다. `t3.micro` 대비 35일 동안 약 4,500~5,500원이 더 든다. |
| 네트워크와 DB | 공개 ALB, 사설 FastAPI, 비공개 RDS PostgreSQL을 쓴다. 외부 API 호출에는 NAT Gateway 1개를 둔다. |
| 통신 방식 | 인터넷에서 ALB까지는 HTTPS를 쓰고, VPC 안에서 앱과 Grafana로 가는 연결은 HTTP를 쓴다. DB 연결과 외부 API 호출은 TLS를 유지한다. |
| 가용성 | ALB와 앱 배치 후보지는 2개 가용 영역(AZ)이다. NAT는 1개, RDS는 Single-AZ다. AZ 장애나 단일 앱 교체 중에는 중단될 수 있다. |
| 리전 | **시드니 `ap-southeast-2`로 시작하고 나중에 서울 `ap-northeast-2`로 전환한다.** 현재 조직 계정은 서울이 차단돼 있다. 서울은 35일 비용이 약 1,500~1,600원 적다. 리전은 `aws_region` 변수로만 지정하고 코드에 고정하지 않는다. |

[단일 EC2 초안](architecture.md)과 [EC2에서 프록시와 DB를 직접 운영하던 안](rag-ec2-draft.md)은 이전 선택과 비용을 비교하기 위해 남겨 둔다.

## 1. 요청과 데이터가 이동하는 경로

```mermaid
flowchart TB
    user["브라우저"] -->|정적 화면| web["Vercel · React"]
    user -->|HTTPS 443| alb
    home["노트북 · 로컬 LLM"] -->|mTLS 8443| alb
    subgraph vpc["AWS VPC · 10.42.0.0/16"]
        alb["퍼블릭 ALB · ACM<br/>sg-alb · AZ A + C"]
        api["사설 EC2 · FastAPI<br/>sg-app · ASG 1~3대"]
        mon["사설 EC2 · Prometheus + Grafana<br/>sg-monitor · 1대"]
        db[("격리된 RDS · pgvector<br/>sg-db · Single-AZ")]
        ep["S3 Gateway Endpoint"]
        nat["퍼블릭 NAT Gateway<br/>AZ A · EIP 1개"]
        alb -->|HTTP 8000| api
        alb -->|monitor 도메인 · HTTP 3000| mon
        mon -->|/metrics 수집 · HTTP 8000| api
        api -->|TLS 5432| db
        api -->|HTTPS 443| ep
        api -->|HTTPS 443| nat
        mon -->|HTTPS 443| nat
    end
    ep --> s3[("비공개 S3 · 원본과 버전")]
    nat -->|IGW| out["외부 LLM API<br/>ECR API · SSM"]
    nat -->|Grafana 장애 알림 · HTTPS 443| discord["Discord 팀 채널"]
    gha["GitHub Actions"] -->|배포 결과| discord
    classDef edge fill:#e4f1ff,stroke:#3770a8,color:#102d48
    classDef app fill:#dcf6ee,stroke:#208064,color:#103d32
    classDef data fill:#fff2d9,stroke:#ac7320,color:#503411
    class alb,nat edge
    class api,mon app
    class db,ep,s3 data
```

화살표는 연결을 시작하는 방향이다. Route 53에서 루트와 `www`는 Vercel, `api`, `monitor`, `worker`는 같은 ALB의 Alias로 연결한다. 서울 배포라면 서울에서 DNS로 검증한 ACM 인증서를 ALB에 붙인다. DNS는 주소를 알려 주고, 브라우저가 ALB에 직접 연결한다.

| 서브넷 | AZ A / AZ C의 예시 CIDR | 배치와 라우팅 |
| --- | --- | --- |
| 퍼블릭 | `10.42.0.0/24` / `10.42.1.0/24` | [ALB는 두 AZ](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/application-load-balancers.html)에 배치한다. A에만 퍼블릭 NAT Gateway와 EIP를 둔다. 기본 경로는 Internet Gateway(IGW)다. |
| 앱 | `10.42.10.0/24` / `10.42.11.0/24` | EC2에 공인 IP를 주지 않는다. 모니터링 서버는 NAT와 같은 A에 둔다. 두 앱 라우팅 테이블의 기본 경로는 NAT다. 같은 리전의 S3는 더 구체적인 접두사 경로로 게이트웨이 엔드포인트를 이용한다. |
| DB | `10.42.20.0/24` / `10.42.21.0/24` | 두 서브넷으로 [DB 서브넷 그룹](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_VPC.WorkingWithRDSInstanceinaVPC.html)을 만들고 실제 DB는 A에 한 대만 둔다. VPC 내부 경로만 두고 `publicly_accessible = false`로 설정한다. |

스터디의 앱과 DB가 공유하던 사설 서브넷을 나누면 DB에서 인터넷으로 나가는 기본 경로 자체를 없앨 수 있다. [NAT 한 개를 공유](https://docs.aws.amazon.com/vpc/latest/userguide/nat-gateway-basics.html)하면 C의 외부 통신에 AZ 간 전송료가 생길 수 있고 A 장애 시 C에서도 외부 API 호출과 새 서버 초기화가 실패할 수 있다.

### SG 체이닝을 유지하는 이유

서브넷은 경로를 정하고 보안 그룹(SG)은 연결을 허용할 상대와 포트를 정한다. 앱의 사설 IP가 바뀌어도 새 인스턴스에 `sg-app`을 붙이면 DB 규칙을 고칠 필요가 없다. [AWS의 ALB 권장 규칙](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-update-security-groups.html)에 맞춰 각 연결의 **직전 발신자**를 참조한다.

| 전용 보안 그룹 | 인바운드 | 새 연결에 허용할 아웃바운드 |
| --- | --- | --- |
| `sg-alb` | 인터넷 TCP 443. 노트북 사용 시 TCP 8443을 추가하고 가능한 경우 워커 출발지로 제한 | `sg-app` TCP 8000과 `sg-monitor` TCP 3000으로 요청과 상태 검사 |
| `sg-app` | `sg-alb`와 `sg-monitor`의 TCP 8000만 | `sg-db` TCP 5432, `sg-monitor` TCP 3100(`Alloy → Loki` 로그 전송), 외부 HTTPS TCP 443. S3 트래픽은 엔드포인트 경로를 따른다. |
| `sg-monitor` | `sg-alb` TCP 3000과 `sg-app` TCP 3100(`Loki` 수신)만 | `sg-app` TCP 8000으로 `/metrics` 수집, 외부 HTTPS TCP 443 |
| `sg-db` | `sg-app` TCP 5432만 | 별도 신규 송신 규칙 없음 |

- [SG 참조](https://docs.aws.amazon.com/vpc/latest/userguide/security-group-rules.html)는 단계마다 독립적이다. ALB가 DB에 직접 연결할 수 없다. 같은 VPC의 다른 서버도 `sg-app`이 없으면 DB에 들어가지 못한다. 이 SG를 무관한 인스턴스에 붙일 권한도 제한한다.
- 기본 전체 송신 규칙을 제거한다. 응답은 상태 추적으로 허용한다. SSH 22, 배스천, 고정 앱 IP는 필요 없다. 운영자는 MFA 후 Session Manager로 접속하고 배포는 SSM Run Command를 쓴다.
- NAT에는 SG를 연결할 수 없다. TCP 443 허용만으로 목적지 도메인은 제한되지 않는다. 기존 송신 프록시를 제거하므로 앱은 제공사 주소를 고정하고 사용자 입력 URL과 임의 리다이렉트를 막는다. 네트워크 수준의 도메인 제한이 필수인 자료는 별도 통제를 마련하기 전까지 사용하지 않는다.

### 모니터링 서버를 따로 두는 이유

앱 서버 안에 Prometheus와 Grafana를 함께 띄우면 두 가지 문제가 생긴다.

- **Grafana 장애가 API 중단으로 번진다.** ASG는 [연결된 로드밸런서 중 하나라도 비정상으로 보고하면](https://docs.aws.amazon.com/autoscaling/ec2/userguide/attach-load-balancer-asg.html) 서버를 교체한다. Grafana만 멈춰도 정상인 FastAPI까지 서버째 지워진다.
- **앱이 여러 대면 수치가 나뉜다.** 서버마다 Prometheus가 따로 떠서 자기 서버의 수치만 저장한다. `monitor` 도메인에 접속할 때마다 다른 서버의 화면이 나올 수 있다.

그래서 다음과 같이 나눈다.

1. ASG에는 `tg-app`만 연결한다. `tg-grafana`에는 모니터링 서버 한 대만 등록한다.
2. Prometheus는 EC2 태그(`Project=korus`, `Role=app`)로 앱 서버를 찾아 사설 IP의 `/metrics`를 수집한다. 앱이 늘거나 교체돼도 설정을 고치지 않는다.
3. IAM 역할을 나눈다. 모니터링 역할에는 `ec2:DescribeInstances`와 Grafana 관리자 암호 읽기를 허용하고, DB와 문서 버킷 권한은 주지 않는다. 앱 역할은 Grafana 암호를 읽을 수 없다.
4. 모니터링 서버는 한 대라서 멈추면 그래프를 볼 수 없지만 API는 계속 동작한다. 컨테이너는 Docker 재시작 정책으로 복구하고, `tg-grafana`의 비정상 상태는 CloudWatch 경보로 알린다.
5. 수치는 모니터링 서버의 디스크에 3일간 보관한다. `dev/`를 매일 삭제하면 수치도 함께 사라진다. 대시보드는 코드로 관리하므로 다시 만들어진다.

### VPC 안에서는 HTTP를 쓰는 이유

브라우저와 ALB 사이는 인터넷을 지나므로 ACM 인증서로 암호화한다. ALB가 암호를 풀고 VPC 안의 앱과 Grafana에는 HTTP로 전달한다.

- **인증서 관리가 줄어든다.** 앱까지 HTTPS로 연결하려면 ASG가 만드는 서버마다 인증서를 넣고 만료 전에 갱신해야 한다.
- **HTTPS로 바꿔도 서버의 신원은 확인되지 않는다.** [ALB는 대상의 인증서를 검증하지 않는다](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/load-balancer-target-groups.html). 같은 문서에 따르면 VPC 안에서 ALB와 대상이 주고받는 트래픽은 패킷 수준에서 인증된다.
- **접근은 SG로 제한한다.** 앱의 8000은 `sg-alb`와 `sg-monitor`만, Grafana의 3000은 `sg-alb`만 연결할 수 있다. 서버에는 공인 IP가 없다.

대신 이 구간의 내용은 암호화되지 않는다. 첫 시연에는 공개·합성 자료만 쓰므로 HTTP로 시작하고, 민감한 문서를 다루게 되면 앱까지 HTTPS로 연결할지 다시 검토한다.

## 2. 24개 학습 항목을 어디에 쓰는가

스터디의 24개 항목에는 개별 서비스와 그 안의 설정 단위가 함께 들어 있다. 모두 이번 설계에 쓰되, 각 항목이 해결하는 문제가 있는지 아래 기준으로 검증한다.

| 영역 | 적용할 항목 | 확인할 동작 |
| --- | --- | --- |
| 네트워크 6개 | VPC, Subnet, Route Table, Internet Gateway, NAT Gateway, S3 Gateway Endpoint | 앱은 외부 API를 호출할 수 있고 DB에는 인터넷 경로가 없다. 같은 리전의 S3는 NAT를 우회한다. |
| 컴퓨팅 5개 | EC2, Launch Template, Auto Scaling Group(ASG), ALB, Target Group | EC2를 교체해도 같은 앱 버전으로 시작하고 정상 대상이 ALB에 자동 등록된다. |
| 저장소 3개 | RDS for PostgreSQL, S3, ECR | 앱을 모두 교체해도 원본, 권한, 벡터, 배포 이미지가 유지된다. |
| 도메인·보안 7개 | Route 53, ACM, Security Group, IAM, Parameter Store, Secrets Manager, Session Manager | 도메인으로 HTTPS 접속이 된다. 관리자는 SSH 없이 접속하며 앱에서 DB 관리자 비밀번호를 읽을 수 없다. |
| 운영 3개 | CloudWatch, SNS, AWS Budgets | 상태 이상과 예산 초과 가능성을 담당자가 이메일로 받는다. |

**24개 모두가 시연의 필수 조건은 아니다.** 학습 목표를 고려해 항목은 유지하고 규모를 줄인다.

- **유지** — SG 참조로 앱과 DB 접근을 한 단계씩 제한한다. ALB가 TLS와 상태 검사를 맡고 RDS가 백업을 관리하므로 Caddy 진입 서버, 자체 대상 갱신 스크립트, DB용 EC2는 뺀다.
- **최소화** — 공인 IP 없는 앱에서 외부 API를 쓰려면 인터넷으로 나갈 경로가 필요하다. 관리 부담을 줄이기 위해 NAT Gateway 1개를 공유한다. 별도 프록시 운영과 AZ별 NAT는 생략한다.
- **나중에 확대** — 앱 한 대로도 서비스할 수 있다. 이번에는 ASG로 자동 교체와 증설을 연습하고, 앱 상시 2대와 RDS Multi-AZ는 가용성 요구가 높아지면 검토한다. SNS는 팀 알림이 필요할 때 유용하다. 소량 문서에는 별도 벡터 DB가 필요 없다.

### EC2 사양과 배포

1. **크기 선택** — Amazon Linux 2023 x86_64에 Docker와 FastAPI 프로세스 1개만 둔다. [T3 사양](https://aws.amazon.com/ec2/instance-types/t3/)상 `t3.nano`와 `t3.micro`는 모두 2 vCPU지만 메모리와 CPU 기준 성능이 다르다. 임베딩 모델 로딩, 대량 OCR, 이미지 빌드는 앱에서 제외한다. DB 연결 풀은 인스턴스당 소수로 제한한다.
2. **축소 시험** — `t3.nano`로 더 줄이려면 부팅, 이미지 교체, SSM 접속, 동시 질문 5건을 포함해 30분간 시험한다. 제안 기준은 OOM과 비정상 재시작 0회, 호스트 가용 메모리 최저 100 MiB 이상, 상태 검사 실패 0회다. 하나라도 실패하거나 아직 측정 전이면 `t3.micro`를 쓴다. CPU 크레딧과 긴 요청의 대기 시간도 비교한다.
3. **새 서버 시작** — Launch Template 버전, AMI와 앱 이미지 다이제스트를 고정한다. 암호화한 gp3 8GB 루트 볼륨은 종료 시 삭제한다. IMDSv2를 강제하고 컨테이너에서 인스턴스 역할이 필요할 때만 hop limit을 2로 둔다. EC2의 CPU 크레딧은 `standard`로 시작한다.
4. **확장과 장애** — ASG의 최소·희망·최대는 1·1·3이다. `instance` 유형의 앱 Target Group(`tg-app`)만 ASG에 연결하고 [ELB 상태 검사](https://docs.aws.amazon.com/autoscaling/ec2/userguide/health-checks-overview.html)를 활성화한다. 초기 유예 300초와 준비 시간 180초를 부팅 실측으로 조정한다. CPU 크레딧이 소진되면 CPU 사용률만으로 대기를 파악하기 어렵다. 목표 추적 정책은 대상당 분당 요청 수 600을 임시 기준으로 두고, 부하 시험으로 대상당 요청 수와 응답 시간을 측정한 뒤 지표와 목표값을 확정한다([부하 시험](../loadtest/README.md)). 정책이 바꾼 대수는 `apply`가 되돌리지 않는다. 발표 중 교체에 대비할 때만 최소·희망을 2로 올린 후 두 AZ의 정상 대상을 확인하고, 발표가 끝나면 1로 복귀한다.
5. **상태 검사** — ALB는 HTTP 8000의 `/health`에서 앱 자체의 200 응답을 본다. `/ready`는 DB와 스키마까지 따로 검사한다. DB 장애로 모든 앱이 연쇄 교체되지 않도록 의존성 실패 시 앱이 해당 요청에 503을 반환한다. [모든 대상이 비정상일 때도 ALB가 요청을 보낼 수 있다](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/target-group-health-checks.html). ALB는 등록된 대상의 신원을 따로 확인하지 않으므로 대상 등록 권한과 SG를 엄격히 제한한다.

### 데이터와 모델 경계

- **DB** — RDS는 `db.t4g.micro` 한 대와 암호화한 gp3 20GB를 쓴다. EC2와 RDS의 CPU 종류는 독립적으로 정한다. 시연 DB에는 자동 백업 7일과 삭제 방지를 적용한다. 일일 개발 DB에는 재생성 가능한 합성 데이터만 둔다. PostgreSQL 16 계열의 [pgvector 지원 버전](https://docs.aws.amazon.com/AmazonRDS/latest/PostgreSQLReleaseNotes/postgresql-extensions.html)을 확인하고 마이그레이션 역할로 `CREATE EXTENSION IF NOT EXISTS vector;`를 한 번 실행한다. `rds.force_ssl=1`과 [`sslmode=verify-full`](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/PostgreSQL.Concepts.General.SSL.html), RDS CA를 사용한다. 소량 문서는 정확 검색으로 시작하고 실제 지연을 측정한 뒤 HNSW를 판단한다.
- **접근 권한** — [Secrets Manager가 관리하는 RDS 마스터 암호](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-secrets-manager.html)는 초기화·관리 용도로만 쓴다. FastAPI는 최소 권한 DB 사용자로 연결한다. 앱 암호와 모델 키는 Parameter Store의 `SecureString`에 별도로 주입한다. 비밀값을 Git, Terraform state, 사용자 데이터, 로그에 넣지 않는다.
- **문서 등록** — 암호화·버전 관리·퍼블릭 차단을 적용한 S3에 원본을 둔다. [S3 Gateway Endpoint](https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-endpoints-s3.html) 정책에는 문서 경로와 [ECR 이미지 레이어 다운로드](https://docs.aws.amazon.com/AmazonECR/latest/userguide/vpc-endpoints.html) 등 부팅에 필요한 읽기를 반영한다. ECR API와 레지스트리, SSM, 로그 전송에는 NAT를 사용한다.
- **검색과 응답** — 문서 ID, 버전, 시행일, 페이지·조항, 권한, 반출 정책, 임베딩 모델을 조각에 연결한다. 질문을 임베딩하기 전에 처리 장소를 검사하고 열람 가능한 유효 버전만 검색한다. 선택한 모든 조각과 질문이 공통으로 허용한 경로에 최소한의 근거만 보낸다. 응답에 실제 출처를 대조하고 원문 열람 때 권한을 재검사한다. 첫 시연에는 공개·합성 자료를 쓴다.

| 모델 경로 | 동작 | 실패 시 처리 |
| --- | --- | --- |
| 외부 API | 반출 허용 자료에만 사용한다. 요청 시간, 토큰, 제공사별 지출을 제한한다. | 근거와 재시도 안내를 반환한다. |
| 집 노트북 | 개인 기기 처리가 승인된 자료만 보낸다. 로컬 전용 자료는 색인과 질문 임베딩도 노트북에서 수행한다. | 오프라인 상태에서는 권한을 적용한 키워드 검색만 제공한다. 외부 API 전환을 금지한다. |
| 미분류·반출 불가 | 외부 모델과 노트북 양쪽으로 전송을 차단한다. | AWS 내부의 키워드 검색만 제공한다. |

> **변경 검토 중 (추후 작업)** — 로컬 LLM은 일부 질문에만 제한적으로 연동할 예정이다. 아래의 mTLS 워커 대신 Tailscale로 개인 PC의 Ollama(`qwen3.5:4b`)를 호출하는 안을 [로컬 LLM 제한 연동 설계](local-llm-tailscale.md)에 정리했다. 팀이 확정하기 전까지 아래 설계를 유지하고 `enable_worker_mtls`는 끈다.

**노트북이 먼저 연결한다.** 공개 API는 ALB 443에서 `api` 호스트와 허용한 API 경로만 받는다. [상호 TLS는 리스너별로 설정](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/create-https-listener.html)하므로 같은 ALB의 `worker.<도메인>:8443`에 검증 모드와 신뢰 저장소를 붙인다. 워커 전용 호스트·경로만 허용하고 나머지는 거부한다. 앱도 등록 기기와 워커 전용 자격 증명을 확인한다. 사용자 리스너에서 워커 요청을 처리하지 않는다. 집에 포트를 열거나 노트북에 AWS 키와 DB 권한을 줄 필요가 없다.

FastAPI는 작업 ID와 `202 Accepted`를 돌려준다. RDS에 등록된 작업을 [`SKIP LOCKED`](https://www.postgresql.org/docs/current/sql-select.html)로 한 건씩 선점하고 임대 만료 시각과 시도 ID를 기록한 뒤 즉시 커밋한다. 추론 중에는 잠금을 잡지 않는다. 배정 직전 권한을 다시 확인하고 늦게 도착한 결과와 중복 제출은 거부한다. 요청자만 결과를 조회할 수 있다. 임시 입력은 완료 또는 만료 시 지운다. 앱을 늘려도 노트북의 동시 추론은 처음에 1건으로 유지한다.

## 3. 4주 개발과 발표 전후 7일의 비용

아래는 **35일 프로젝트 총액**이다. 세부 금액과 산식은 전환 목표인 서울 기준이며, 먼저 배포할 시드니의 총액은 표의 마지막 열에 있다. 서울에서 앱과 모니터링에 `t3.micro`를 한 대씩 쓰는 기준으로 개발일 28일 모두 한 시간씩 코딩하면 **62,977원**, 두 시간씩 코딩하면 **70,343원**이다. 열네 번씩 섞으면 **66,660원**이다. 시연 7일은 한 번만 더한다. RDS와 워커 인증을 계속 켠 조건이므로 `enable_rds = false`로 개발하는 날은 이보다 적게 든다.

| 하루 코딩 시간 | 개발 28일 | 시연 168시간 | 공통 비용·예비비 | 서울 합계 | 시드니 합계 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1시간 | 13,060원 | 44,196원 | 5,722원 | **62,977원** | **64,438원** |
| 1시간과 2시간을 각 14일 | 16,743원 | 44,196원 | 5,722원 | **66,660원** | **68,213원** |
| 2시간 | 20,426원 | 44,196원 | 5,722원 | **70,343원** | **71,989원** |

개발·시연·공통 비용의 세부 열은 서울 기준이다. 합계는 원 단위 반올림 전 금액을 더했다. 시연 열에는 공통 비용을 제외한 7일간의 사용료만 담았다. 이전의 1주 단독 추정에는 RDS 저장소 한 달치와 예비비가 포함됐다. 이번에는 매일 개발 DB까지 삭제하므로 저장소를 사용 시간에 비례해 계산했다.

### 한 시간 코딩해도 NAT와 ALB는 두 시간으로 잡는 이유

[NAT Gateway](https://aws.amazon.com/vpc/pricing/)와 [ALB](https://aws.amazon.com/elasticloadbalancing/pricing/)는 각각 사용한 시간 중 한 시간 미만을 한 시간으로 올린다. 코딩 외에 하루 30분을 기동과 정리에 쓴다고 가정했다. 실제 사용량은 생성·삭제 완료 시각에 따라 다르다.

| 매일 코딩 | 순수 코딩 + 시연 | 하루 30분을 더한 리소스 시간 `H` | 일별로 올림한 NAT·ALB 각각의 시간 `N` |
| --- | ---: | ---: | ---: |
| 1시간 | 28 + 168 = 196시간 | 28 × 1.5 + 168 = 210시간 | 28 × 2 + 168 = 224시간 |
| 2시간 | 56 + 168 = 224시간 | 28 × 2.5 + 168 = 238시간 | 28 × 3 + 168 = 252시간 |

- 하루 1~2시간 안에 **생성부터 삭제 완료까지** 끝낸다고 가정하면 서울 총액은 **57,283~64,649원**이다. 첫 실습 때 각 리소스가 실제로 존재한 시간을 기록한다.
- 매일 90분씩 코딩하고 생성·삭제 30분을 포함해 정확히 2시간에 끝내면 서울에서 **64,649원**이다. 2시간을 조금이라도 넘기는 날에는 NAT와 ALB가 각각 다음 시간 단위로 넘어갈 수 있다.
- 시연 전후 준비와 정리에 4시간을 더 쓰고 발표 중 앱 한 대를 4시간 추가하면 서울 총액은 **64,122~71,487원**이다.
- 평일 20일만 개발하고 시연 7일을 유지하면 기본 조건에서 **59,246~64,507원**이다.
- NAT, ALB, 공인 IPv4 3개만 서울에서 730시간 유지하면 약 **116,234원**이다. ASG 대수만 0으로 줄여서는 이 비용을 막을 수 없다.

### 앱 EC2 선택에 따른 35일 총액

모니터링 서버는 모든 행에서 `t3.micro` 한 대다.

| 앱 EC2 종류 | 구조와 메모리 | 서울 시간당 달러 | 1시간씩 코딩 | 2시간씩 코딩 |
| --- | --- | ---: | ---: | ---: |
| `t3.nano` | x86_64 · 0.5 GiB | 0.0065 | 60,725원 | 67,790원 |
| **`t3.micro`** | **x86_64 · 1 GiB** | **0.0130** | **62,977원** | **70,343원** |
| `t3.small` | x86_64 · 2 GiB | 0.0260 | 67,481원 | 75,448원 |
| `t4g.micro` | ARM64 · 1 GiB | 0.0104 | 62,076원 | 69,322원 |

`t3.micro`는 기존 스터디의 x86_64 환경을 유지한다. `t3.nano`로 내리면 35일 동안 약 2,300~2,600원을 더 아끼지만 호스트 메모리는 절반으로 줄어든다. 한 주 연속 시연을 우선해 `micro`를 기본값으로 둔다.

### 단가와 재계산

2026-12-22 KST [AWS Price List](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/price-changes.html) 조회값이다. 온디맨드 Linux, 환율 1,500원, 부가세 10%, 월 환산 730시간, 크레딧·약정 할인 미적용 기준이다.

| 항목 | 서울 단가·사용량 가정 | 시드니에서 다른 단가 |
| --- | --- | --- |
| NAT·ALB | NAT 시간당 $0.059, ALB 시간당 $0.0225, 워커 인증용 신뢰 저장소 1개 시간당 $0.005 | ALB $0.0252, 신뢰 저장소 $0.0056 |
| 네트워크 사용량 | [공인 IPv4](https://aws.amazon.com/vpc/pricing/) 3개 각 시간당 $0.005, 평균 0.1 LCU × $0.008, NAT 처리량 총 5GB × $0.059 | 동일 |
| 앱·모니터링 각 1대 | [EC2](https://aws.amazon.com/ec2/pricing/on-demand/) `t3.micro` 시간당 $0.013, [EBS gp3](https://aws.amazon.com/ebs/pricing/) 8GB × 월 $0.0912/GB | $0.0132, $0.096/GB |
| DB | [RDS PostgreSQL](https://aws.amazon.com/rds/postgresql/pricing/) `db.t4g.micro` Single-AZ 시간당 $0.025, gp3 20GB × 월 $0.131/GB, [Secrets Manager](https://aws.amazon.com/secrets-manager/pricing/) 1개 월 $0.40 | gp3 $0.138/GB |
| 35일 유지 | [Route 53](https://aws.amazon.com/route53/pricing/) 기본 호스팅 영역 1개 × 2개 청구월 × $0.50, [ECR](https://aws.amazon.com/ecr/pricing/) 평균 1GB × 월 $0.10, [S3](https://aws.amazon.com/s3/pricing/) 평균 2GB × 월 $0.025/GB | 동일 |
| 기타 사용료 예비비 | 전체 기간 $2. 로그, 경보, SNS, 요청, AZ 간 전송, 소량의 백업 등에 배정 | 동일 가정 |

아래 식에서 `P`는 EC2 시간당 단가, `X`는 ASG가 기본 1대 외에 사용한 추가 대수 × 시간이다. 기본 표는 `X = 0`이다. 모니터링 서버는 앱 대수와 관계없이 `H`시간 동안 한 대만 쓴다. 신뢰 저장소와 DB 시크릿은 예산상 올림한 시간 `N`을 사용한다. EBS와 [RDS 저장소](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/User_DBInstanceBilling.html)는 시간 비례로 근사했다.

```text
서울 공통 비용(USD) = 2 × 0.50 + (0.10 + 2 × 0.025) × 35 × 24 ÷ 730 + 5 × 0.059 + 2
올림 비용(USD) = N × (0.059 + 0.0225 + 0.005 + 0.40 ÷ 730)
시간 비례 비용(USD) = H × (3 × 0.005 + 0.1 × 0.008 + 0.025 + 20 × 0.131 ÷ 730)
앱 비용(USD) = (H + X) × (P + 8 × 0.0912 ÷ 730)
모니터링 비용(USD) = H × (0.013 + 8 × 0.0912 ÷ 730)
예상액(원) = (공통 비용 + 올림 비용 + 시간 비례 비용 + 앱 비용 + 모니터링 비용) × 1,500 × 1.1
```

예비비는 지출 상한이 아니다. 잔여 EIP·스냅샷, 추가 공인 IP, RDS CPU 초과 크레딧, 대량 전송, 로그와 환율에 따라 증가할 수 있다. 도메인 구입비, 외부 LLM·임베딩 사용료, Vercel 요금, 노트북 전기료는 제외했다.

## 4. 매일 지울 것과 남길 것

개발용 DB는 다음 날 다시 만들 수 있는 데이터만 담는다. **개발 환경만 대상으로 `terraform plan -destroy`를 검토**하고, 영구 자원과 시연 환경이 계획에 섞이지 않았는지 확인한 뒤에만 해당 환경을 삭제한다. 아래 경로와 절차는 구현 계획이다.

| Terraform 상태 | 수명 | 포함하는 자원 |
| --- | --- | --- |
| `bootstrap/` | 팀 공용으로 유지 | 암호화·버전 관리·공개 차단을 적용한 [S3 원격 상태와 잠금](https://developer.hashicorp.com/terraform/language/backend/s3), GitHub OIDC, 예산 알림 |
| `shared/` | 프로젝트 기간 유지 | VPC·서브넷·IGW, 라우팅 테이블, S3 엔드포인트, 전용 SG, Route 53 영역과 ACM 검증 레코드, 인증서, 문서 버킷, ECR, Parameter Store, SNS, 로그 그룹 |
| `dev/` | 매일 생성·삭제 | NAT와 EIP, 앱 기본 경로, ALB와 리스너·신뢰 저장소·Target Group, 서비스 Alias, ASG·Launch Template·EC2·루트 EBS, 모니터링 EC2와 루트 EBS, 실습 RDS와 관리형 시크릿, 환경 경보 |
| `demo/` | 발표 전후 7일 | 같은 모듈로 만든 시연 전용 환경과 보호된 DB. 일일 삭제 역할이 접근할 수 없도록 상태 키와 배포 권한을 분리한다. |

**한 번에 한 환경만 가동한다.** 같은 앱 라우팅 테이블의 기본 경로와 서비스 Alias를 두 상태가 동시에 관리하지 않도록 전환 전에 기존 환경이 비었는지 확인한다. 배포와 삭제 작업은 같은 동시 실행 그룹에서 직렬화한다. 매일 인증서와 호스팅 영역을 다시 만들지 않는다.

### 하루 개발 순서

1. **시작** — 개발 환경을 만든다. NAT와 S3 경로가 준비되면 ASG를 시작하고, DB가 준비되면 마이그레이션과 테스트 데이터 적재를 한 번 실행한다. S3의 버전이 지정된 합성 자료와 재사용 가능한 임베딩을 사용해 매일 유료 모델로 다시 색인하지 않는다.
2. **확인** — ALB의 정상 대상, `/health`와 `/ready`, DB 확장, HTTPS 연결과 테스트 질의 응답을 확인한다. 시크릿이 재생성되므로 전날의 주소나 암호를 재사용하지 않는다.
3. **종료** — 신규 작업을 중지하고 진행 중인 요청을 마친다. [개발용 삭제 계획](https://developer.hashicorp.com/terraform/cli/commands/destroy)에는 개발 환경만 있어야 한다. 재생성이 검증된 일회용 DB만 최종 스냅샷과 자동 백업 보존을 생략한다. 보존할 변경이 있으면 백업을 확인한 뒤 정리한다.
4. **잔여 요금 확인** — 서비스 Alias를 제거한 뒤 ALB를 정리한다. ASG, EC2, EBS, RDS, NAT, 신뢰 저장소와 리스너가 사라졌는지 확인한다. [NAT를 삭제해도 EIP는 반환되지 않으므로](https://docs.aws.amazon.com/vpc/latest/userguide/nat-gateway-working-with.html) EIP와 NAT로 향하던 경로도 개발 상태에서 관리한다. 예상 밖 스냅샷과 남은 EIP를 따로 확인하고 생성·삭제 완료 시각을 기록한다.

**야간 자동 종료 안전망 (`dev/` 전용)** — 수동 삭제를 빠뜨려 NAT·ALB·EC2가 밤새 켜져 있지 않도록, GitHub Actions 스케줄(KST 02:00, UTC 17:00)이 `dev/`를 `destroy`하고 남은 과금 자원을 확인해 Discord로 알린다. 야간 작업이 필요하면 Repository Variable `DEV_SKIP_NIGHTLY`를 `true`로 둔다. `bootstrap/`·`shared/`·`demo/`에는 적용하지 않는다.

### 배포와 시연

- **인프라** — PR에서 `fmt`, `validate`, `plan`으로 삭제·교체를 확인한다. 배포용 `apply`는 `main`의 `push`에서 보호된 환경을 통해 실행한다. 일일 실습의 생성·삭제는 별도 개발 환경에만 허용하고 시연 중에는 실행을 차단한다. GitHub OIDC 역할은 저장소·브랜치 또는 환경별로 제한한다.
- **앱** — 백엔드는 `linux/amd64` 이미지를 ECR에 올리고 검증한 다이제스트를 Parameter Store에 기록한다. 새 서버도 같은 값을 읽는다. 가동 중에는 [SSM Run Command](https://docs.aws.amazon.com/systems-manager/latest/userguide/run-command.html)로 순차 배포한다. 오류 시 직전 다이제스트를 복원하고 재배포한다. 모니터링 서버는 앱과 별도로 배포하고 롤백한다. 프론트는 Vercel에서 같은 API 도메인을 사용한다.
- **운영** — CloudWatch에서 앱과 Grafana의 정상 대상 0개, 대상 5xx, RDS 여유 저장 공간, CPU 크레딧을 관찰한다. 경보는 SNS 이메일로 보낸다. 앱 서버의 무응답, 5xx, 응답 지연은 Grafana가 디스코드로 알리고, 배포의 성공·실패는 GitHub Actions가 디스코드로 알린다. 모니터링 서버가 멈추면 Grafana 알림도 멈추므로 CloudWatch 경보를 함께 둔다. 앱 로그는 요청 ID·지연·오류 코드만 14일 보관한다. 35일 누계와 월별 청구를 구분하고 [AWS Budgets](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html)에서 월별 예상 지출의 실사용 50%·80%, 예측 100%를 알린다. 알림은 지연될 수 있으므로 매일 잔여 자원을 확인한다.
- **시연 종료** — 시연 시작과 종료 시각을 미리 기록한다. 168시간 동안 자동 종료를 막는다. 종료 후에는 보존할 데이터를 백업하고 복구 가능 여부를 확인한다. 시연 DB의 삭제 방지 해제와 [최종 스냅샷 생성](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_DeleteInstance.html)을 별도 계획으로 검토한 뒤 시연 환경을 정리한다. [RDS 임시 정지](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_StopInstance.html)는 7일 뒤 자동 재시작되며 저장소 비용이 남는다. 스냅샷과 공용 저장소의 보관 기한도 정한다.

## 5. 첫 리허설에서 검증할 것

- [ ] 배포 계정의 허용 리전, T3 제공 AZ, RDS 엔진·pgvector 지원, 도메인 위임과 ACM 검증을 확인한다.
- [ ] React에서 HTTPS로 `/health`를 호출한다. ALB 이외의 앱 진입, 앱 SG 외부의 DB 연결, SSH, 앱 역할의 마스터 시크릿 조회는 모두 거부돼야 한다.
- [ ] 앱을 1→3→1대로 조절해 대상 등록·해제, 세션과 작업 상태, 이미지 롤백을 확인한다. DB 장애 시 앱은 503을 반환하되 ASG가 앱을 전부 교체하지 않아야 한다.
- [ ] Grafana를 중지해도 앱 서버가 교체되지 않고 `api` 응답이 유지되는지 확인한다. 앱을 3대로 늘렸을 때 세 서버의 수치가 한 대시보드에 모두 보여야 한다.
- [ ] 같은 질문을 두 권한으로 시험한다. 미등록 노트북과 만료된 작업은 거부하고, 워커 오프라인 시 로컬 전용 자료의 외부 임베딩·생성 요청은 모두 0건이어야 한다.
- [ ] 개발용 삭제 후 재생성해 버킷·이미지·시크릿 경계, DB 초기화와 첫 검색을 확인한다. 실제 NAT·ALB 사용 시간, 메모리와 청구 내역으로 예산을 보정한다.
