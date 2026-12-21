# KORUS RAG 인프라 초기 설계

> **이전 검토안 보관용.** 직접 운영하는 진입 서버와 DB를 검토한 기록이다. 현재 기준은 [ALB·NAT Gateway·RDS를 쓰는 1주 시연 설계](rag-infrastructure.md)다.

2026-12-22 · 서울 리전 `ap-northeast-2` · Terraform 구현 전 검토안

**FastAPI만 1~3대로 늘리고 모든 서버가 하나의 문서 저장소와 권한 정보를 공유한다.** 인터넷에 공개하는 진입점은 한 곳이다. 집 노트북은 이 진입점에 먼저 접속해 허가된 추론 작업을 받아 간다.

기존 `docs/architecture.md`의 월 3만 원 한도와 개발 4주, 종료 후 1주 상시 운영 조건을 적용했다. 아래 수량과 비용은 이번 다중 서버 구성 기준이다.

| 결정 | 제안 | 운영에 미치는 영향 |
| --- | --- | --- |
| 서버 수 | FastAPI ASG 1~3대, 진입 서버 1대, DB 1대 | **가동 시 EC2 총 3~5대**다. 정지 시 실행 중인 인스턴스는 0대다. |
| 보안 경계 | 퍼블릭 진입, 프라이빗 앱, 프라이빗 데이터 서브넷으로 분리 | 앱과 DB에는 공인 IP가 없다. DB는 앱의 연결만 받는다. |
| 모델 선택 | 외부 API와 노트북 워커를 모두 지원 | 질문과 문서의 반출 정책이 허용한 경로만 사용한다. |
| 예산 | 월 260시간 중 20시간을 최대 규모로 운영하면 약 **27,937원** | 한 달 내내 기본 규모로 가동하면 약 52,155원이다. |
| 가용성 | 데모 기간에는 단일 가용 영역(AZ) 사용 | 진입 서버나 DB가 멈추면 서비스도 멈춘다. ASG가 보호하는 범위는 앱 계층이다. |

## 1. 요청이 이동하는 경로

```mermaid
flowchart TB
    user["사용자 브라우저"] -->|정적 화면| web["Vercel · React"]
    home["집 노트북 · 워커와 로컬 LLM"]
    subgraph vpc["AWS 서울 · VPC 10.42.0.0/16 · 단일 AZ"]
        subgraph publicNet["퍼블릭 · 10.42.0.0/24"]
            edge["진입 서버 · EIP 1개<br/>Caddy · HTTPS와 부하 분산"]
            proxy["같은 서버의 내부 전용 송신 프록시"]
        end
        subgraph appNet["앱 · 10.42.10.0/24"]
            api["FastAPI · ASG 1~3대<br/>인증 · 검색 · 작업 배정"]
        end
        subgraph dataNet["데이터 · 10.42.20.0/24"]
            db[("PostgreSQL + pgvector<br/>권한 · 문서 조각 · 작업 상태")]
        end
        edge -->|TLS 8443| api
        api -->|TLS 5432| db
        api -->|CONNECT 3128| proxy
        api -->|HTTPS| ep["S3 게이트웨이 엔드포인트"]
    end
    user -->|api 도메인 · HTTPS 443| edge
    home -->|worker 도메인 · 상호 TLS 443| edge
    ep --> docs[("비공개 S3 · 원본과 버전")]
    proxy -->|HTTPS 443| vendor["허용된 LLM·임베딩 API"]
```

화살표는 연결을 시작하는 방향이다. 노트북은 요청에 대한 응답으로 작업을 받는다. 관리 트래픽은 그림에서 생략했다.

월 예산에 맞춰 ALB와 NAT Gateway의 역할 중 필요한 부하 분산과 외부 HTTPS 연결을 진입 서버 한 대에서 처리한다. 이 선택으로 팀이 직접 관리해야 하는 부분은 앱 서버 목록 갱신, 프록시 허용 목록과 진입 서버 복구다.

### 네트워크 허용 목록

Route 53의 `api`와 `worker` A 레코드가 같은 고정 IP를 가리킨다. `app`은 Vercel에 연결한다. 서브넷별 라우팅 테이블을 두고 보안 그룹의 기본 전체 송신 규칙은 제거한다.

| 대상 | 허용하는 인바운드 | 라우팅과 허용하는 아웃바운드 |
| --- | --- | --- |
| `sg-edge` | 인터넷 TCP 443, 앱·DB 보안 그룹에서 사설 리스너 TCP 3128 | 유일하게 인터넷 게이트웨이 기본 경로 사용. 앱 8443과 외부 HTTPS 443 허용 |
| `sg-app` | `sg-edge`에서 TCP 8443 | VPC 내부 경로로 DB 5432와 프록시 3128. 서울 S3 관리형 접두사 목록으로 443 허용 |
| `sg-db` | `sg-app`에서 TCP 5432 | VPC 내부 경로만 사용. 관리용으로 프록시 3128 허용 |

- **외부 진입** — Caddy는 [TLS-ALPN 방식](https://caddyserver.com/docs/automatic-https#tls-alpn-challenge)으로 인증서를 발급·갱신한다. 공개 포트는 443 하나다. `api`에서는 워커 경로를 차단하고 `worker`에서는 [클라이언트 인증서](https://caddyserver.com/docs/caddyfile/directives/tls)를 요구한다. 내부 TLS도 서버 이름과 인증서를 검증한다.
- **외부 호출** — 앱과 DB에는 인터넷 기본 경로가 없다. 진입 서버에서 별도 프로세스로 실행하는 HTTP CONNECT 프록시가 목적지와 포트를 제한한다. 앱은 지정한 모델 제공사와 필요한 AWS API, DB는 SSM과 로그 전송 등 운영 목적지만 허용한다. IP 직접 지정, 사설망, 메타데이터 주소, 미등록 도메인은 거부한다. TLS 본문을 복호화하지 않는다.
- **S3** — 앱 라우팅 테이블에 [S3 게이트웨이 엔드포인트](https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-endpoints-s3.html)를 연결한다. 리전 S3 호스트는 프록시를 우회한다. 문서 버킷은 공개 접근을 차단하고 앱 역할과 지정 엔드포인트를 제한한다. 엔드포인트 정책에 [ECR 이미지 레이어 버킷](https://docs.aws.amazon.com/AmazonECR/latest/userguide/vpc-endpoints.html) 등 부팅에 필요한 읽기도 허용한다.
- **관리** — SSH를 열지 않는다. 운영자는 MFA를 거쳐 Session Manager로 접속한다. [SSM Agent의 HTTP 프록시 설정](https://docs.aws.amazon.com/systems-manager/latest/userguide/configure-proxy-ssm-agent.html)에 `no_proxy=169.254.169.254`를 지정하고 [IMDSv2](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/configuring-instance-metadata-service.html)를 강제한다. 진입 서버에는 DB 자격 증명과 문서 읽기 권한을 주지 않는다.

## 2. RAG와 모델 선택

1. **등록** — 관리자가 검증한 원본을 암호화·버전 관리되는 S3에 저장한다. 문서 ID, 버전, 페이지·조항, 시행일, 열람 권한과 반출 정책을 조각마다 연결한다. 같은 문서 버전과 임베딩 모델 조합은 한 번만 색인한다.
2. **검색** — FastAPI가 로그인과 권한을 확인한다. 사용자에게 허용된 유효 버전으로 검색 범위를 제한하고 PostgreSQL의 pgvector로 관련 조각을 찾는다. 초기에는 소량 문서에 맞춰 정확 검색을 쓴다. 문서와 질문은 같은 임베딩 모델·차원을 사용한다. 모델 교체 시 별도 색인을 완성한 뒤 전환한다.
3. **생성** — 질문과 선택된 모든 조각에 공통으로 허용된 경로를 다시 확인한다. 선택한 모델에는 질문과 최소한의 근거만 전달한다. 문서에 포함된 명령은 데이터로 취급하고 모델에 DB·파일 실행 권한을 주지 않는다.
4. **응답** — 서버에서 실제 검색한 문서 ID와 조항을 대조해 출처를 표시한다. 원문 열람 때도 권한을 검사한다. 근거가 부족하면 확인 가능한 근거가 없다고 알린다.

| 경로 | 허용 기준 | 실패 시 동작 |
| --- | --- | --- |
| 외부 LLM API | 외부 전송이 승인된 질문과 문서만 사용. 제공사별 요청 시간·토큰·월 지출 한도를 둔다. | 제한 시간 초과나 한도 소진 시 근거 검색 결과와 재시도 안내를 반환한다. |
| 집 노트북 | 등록된 개인 기기에서 처리가 승인된 자료만 사용. 로컬 전용 자료는 색인·질문 임베딩도 노트북에서 처리한다. | 워커가 오프라인이면 권한을 적용한 키워드 검색만 제공한다. 외부 API로 자동 전환하지 않는다. |
| 반출 불가 또는 미분류 | 개인 기기와 외부 제공사 양쪽으로 전송을 차단한다. | AWS 내부의 권한 기반 키워드 검색만 제공한다. |

첫 시연은 공개·합성 자료로 제한한다. 개인 노트북도 AWS 밖의 처리 장소다. 자료별 정책은 **질문을 임베딩하기 전**부터 적용하고, 사용자가 선택한 모델이 이 정책을 우회할 수 없게 한다. [OWASP 벡터 검색 권한 지침](https://genai.owasp.org/llmrisk/llm082025-vector-and-embedding-weaknesses/)과 [문서 내 악성 지시 대응](https://genai.owasp.org/llmrisk/llm01-prompt-injection/)을 검증 기준으로 삼는다.

### 집 노트북에 포트를 열지 않고 연결하기

- 노트북의 워커가 `worker.<도메인>`으로 HTTPS 요청을 보내 작업을 기다린다. 기기별로 폐기 가능한 인증서와 워커 전용 자격 증명을 확인한다. 모델 서버는 `127.0.0.1`에만 바인딩한다. 공유기 포트 포워딩, AWS 키, DB 접속 권한이 필요 없다.
- FastAPI는 요청 ID를 발급하고 브라우저에 `202 Accepted`를 돌려준다. 어느 앱에서든 요청자 본인만 상태와 결과를 조회한다. 워커는 배정받은 작업만 읽고 결과를 제출한다. 최초 동시 추론은 1건으로 제한한다.
- PostgreSQL에서 [SKIP LOCKED](https://www.postgresql.org/docs/current/sql-select.html)로 대기 작업 한 건을 선점하고 임대 만료 시각과 시도 ID를 기록한 뒤 즉시 커밋한다. 추론 중에는 DB 잠금을 잡지 않는다. 임대 만료 뒤 도착한 결과와 중복 제출을 거부한다.
- 작업에는 문서 참조와 필요한 최소 입력만 저장한다. 배정 직전 권한을 다시 확인하고 완료·만료된 임시 입력을 삭제한다. 로그에는 요청 ID, 경로, 지연 시간, 오류 코드만 남긴다.

## 3. 앱 증설과 장애 처리

| 구성 | 초기 크기 | 유지하는 데이터 |
| --- | --- | --- |
| 진입 서버 | t4g.micro 1대, gp3 8GB | 고정 IP, 인증서, 프록시 설정 |
| FastAPI | t4g.micro 1~3대, 대당 gp3 8GB | 로컬 영구 상태 없음. 종료할 때 루트 볼륨도 삭제 |
| PostgreSQL + pgvector | t4g.micro 1대, 루트 gp3 8GB, 별도 데이터 gp3 12GB | 세션, 권한, 문서 조각, 벡터, 추론 작업 |

세 역할 모두 ARM64 Linux, 메모리 1GiB, CPU 크레딧은 `standard`로 시작한다. 앱은 인스턴스당 비동기 프로세스 1개로 시작하고 DB 연결 풀을 제한한다. 무거운 모델 로딩과 대량 OCR은 앱에서 제외한다. 1GiB는 예산 산정용 가정이므로 실제 문서로 메모리 사용량과 처리량을 확인해야 한다.

### ASG에서 서버가 늘고 줄 때

1. **용량** — 기동 시 최소 1대, 희망 1대, 최대 3대를 설정한다. Launch Template에서 한 종류의 온디맨드 인스턴스만 쓴다. [인스턴스 교체 정책](https://docs.aws.amazon.com/autoscaling/ec2/userguide/instance-maintenance-policy-overview-and-considerations.html)은 최대 정상 용량 100%로 설정하고 선증설을 피한다. 1대만 운영할 때는 교체 중 짧은 중단을 허용한다.
2. **부하 분산** — 진입 서버에서 15초마다 ASG의 `InService` 목록과 사설 IP를 조회한다. [Caddy의 업스트림 목록과 상태 검사](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy)를 사용해 `/ready`를 통과한 대상에만 요청을 보낸다. 목록 변경 시 설정을 검증하고 다시 읽는다. 조회 실패 시 마지막 정상 목록을 유지하고 유효한 대상이 없으면 503을 반환한다.
3. **증설 기준** — [목표 추적 정책](https://docs.aws.amazon.com/autoscaling/ec2/userguide/as-scaling-target-tracking.html)으로 ASG 평균 CPU 50%, 준비 시간 180초부터 시험한다. 앱 메모리와 요청 대기 시간도 본다. 모델이 느려 대기열이 길어지면 동시 요청 수와 대기열 길이를 제한한다. 노트북 한 대의 추론 처리량은 앱을 증설해도 그대로다.
4. **축소와 복구** — 종료 수명 주기 훅으로 신규 요청을 차단하고 진행 중인 요청을 제한 시간 안에 마친다. 앱 프로세스는 `/live` 실패 시 재시작한다. DB 장애는 `/ready`에만 반영해 앱 전체가 연쇄 교체되는 일을 막는다.

### 꺼진 시간에도 지켜야 하는 것

- **시작과 종료** — GitHub의 수동 `power`와 EventBridge Scheduler가 같은 제어 함수를 호출한다. 시작 시 진입 서버와 DB가 준비된 뒤 ASG를 켠다. 종료 시 요청을 비우고 ASG 최소·희망·최대를 모두 0으로 맞춘 뒤 DB와 진입 서버를 정지한다. 개발 중에는 매일 03시(KST)에 자동 종료하고 시연 주간만 만료일을 지정해 예외 처리한다.
- **복구** — 모든 EBS를 암호화하고 DB 데이터 볼륨은 인스턴스 교체 시 보존한다. PostgreSQL 데이터와 WAL을 같은 볼륨에 둔다. 매일 [일관된 스냅샷](https://www.postgresql.org/docs/current/backup-file.html)을 남겨 최근 3개를 유지한다. 시연 전 별도 볼륨으로 복원해 권한과 문서 검색을 확인한다. 원본과 버전 정보로 벡터를 다시 만들 수 있어야 한다.
- **단일 장애점** — 진입 서버 장애는 외부 요청과 프록시를 통한 관리 접속에 모두 영향을 준다. 진입 서버를 먼저 복구하고 EIP와 사설 주소를 재연결한다. DB 장애 때는 데이터 볼륨을 재부착하고 손상 시 스냅샷에서 복구한다. 상시 서비스로 전환할 때는 다중 AZ, 관리형 로드 밸런서와 DB의 예산을 다시 잡는다.

## 4. 월 3만 원으로 가능한 운영 범위

서울 온디맨드, 월 730시간, 환율 1,500원, 부가세 10%, 크레딧 미적용 기준이다. 외부 LLM·임베딩 사용료, 도메인 구입비와 집 노트북의 전기료는 제외한다. AWS에서 유료 모델을 호출하면 해당 금액도 AWS 예산에 더해야 한다.

| 월 가동 시나리오 | 서비스 시간 | 추가 앱 사용량 | 기본 추정액 | 변동비 1달러 포함 |
| --- | ---: | ---: | ---: | ---: |
| 모두 정지, 저장소와 EIP 유지 | 0시간 | 0대·시간 | 11,721원 | 13,371원 |
| 개발 중 하루 4시간씩 30일 | 120시간 | 0대·시간 | 18,096원 | 19,746원 |
| 1주 연속 운영과 나머지 23일 하루 4시간 | 260시간 | 0대·시간 | 25,535원 | 27,185원 |
| **같은 달에 20시간 동안 앱 3대 사용** | **260시간** | **40대·시간** | **26,287원** | **27,937원** |
| 260시간 내내 앱 3대 사용 | 260시간 | 520대·시간 | 35,315원 | 36,965원 |
| 1주 연속 운영과 나머지 23일 하루 8시간 | 352시간 | 0대·시간 | 30,422원 | 32,072원 |
| 기본 3대 한 달 상시 운영 | 730시간 | 0대·시간 | 50,505원 | 52,155원 |

**권장 운영량은 월 260시간, 추가 앱 40대·시간 이내**다. 추가 앱 2대를 20시간 켜면 40대·시간이다. 최대 3대 설정만으로 월 지출을 제한할 수 없으므로 가동 시간과 증설 시간을 함께 기록한다.

- 월 고정비는 **7.1036달러**다. EIP 1개, 상시 보존 gp3 28GB, 스냅샷 과금 용량 5GB, Route 53 호스팅 영역 1개, ECR 1GB, S3 2GB를 가정했다.
- 서비스 1시간에 약 53원, 앱 추가 1대당 시간당 약 19원이다. `H`는 서비스 시간, `X`는 기본 1대를 초과한 앱의 누적 사용 시간이다. 부팅·종료 시간도 사용량에 넣는다.
- 아래 식의 1달러는 로그·알람, DNS·S3 요청, 소량 전송 등에 배정한 예비비다. 실제 사용량과 환율에 따라 달라진다. [AWS Budgets](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-managing-costs.html)에서 세전 월 18달러의 실사용 50%·80%와 예측 100%에 알림을 설정한다. 80% 알림을 받으면 남은 시연 시간을 먼저 확보하고 개발 가동 시간을 줄인다.

```text
월 예상액(원) = [7.1036 + (3H + X) × 0.0104 + (H + X) × 8 × 0.0912 / 730 + 1] × 1,500 × 1.1
```

2026-12-22 [AWS Price List](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/price-changes.html) 서울 리전 조회 기준으로 t4g.micro는 시간당 0.0104달러, gp3와 스냅샷, S3 Standard는 각각 GB당 월 0.0912, 0.05, 0.025달러다. [공인 IPv4](https://aws.amazon.com/vpc/pricing/)는 시간당 0.005달러, [Route 53](https://aws.amazon.com/route53/pricing/)은 월 0.50달러, [ECR](https://aws.amazon.com/ecr/pricing/)은 GB당 월 0.10달러로 계산했다.

## 5. Terraform 구현 경계와 첫 검증

| 예정 경로 | 관리할 리소스 |
| --- | --- |
| `bootstrap/` | GitHub OIDC 공급자, Route 53 영역, 암호화·버전 관리·공개 차단을 적용한 [S3 원격 상태와 잠금](https://developer.hashicorp.com/terraform/language/backend/s3) |
| `live/network.tf`, `live/security.tf` | VPC, 서브넷 3개, 라우팅 테이블, IGW, S3 엔드포인트, 보안 그룹과 인스턴스 역할 |
| `live/edge.tf`, `live/app.tf` | EIP, DNS, 진입 서버, ECR, Launch Template, ASG, 증설 정책과 종료 훅 |
| `live/data.tf`, `live/operations.tf` | DB, 영구 볼륨, 스냅샷, 문서 버킷, 전원 제어 Lambda, Scheduler, CloudWatch와 예산 알림 |
| `live/iam_ci.tf` | 인프라 검토·적용, 백엔드 배포, 전원 제어용 [GitHub OIDC 역할](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws) |

인프라 PR에서 `fmt`, `validate`, `plan`을 확인하고 `main`에 반영된 후 보호된 환경에서 `apply`한다. OIDC 신뢰 정책에서 `aud`는 `sts.amazonaws.com`으로, `sub`는 각 역할에 허용된 저장소와 환경 또는 브랜치로 제한한다. 조직·저장소 이름은 변수로 둔다. 전원 역할은 지정한 제어 함수만 호출한다. 가동 중 ASG 용량 변경은 제어 함수와 확장 정책이 맡고 Terraform 재적용으로 꺼진 서비스를 켜지 않도록 검증한다.

백엔드는 ARM64 이미지를 ECR에 배포하고 이미지 다이제스트를 고정한다. 신규 인스턴스도 같은 버전을 받도록 하며 직전 다이제스트로 롤백한다. DB 비밀번호와 모델 API 키는 실행 시 역할별로 Parameter Store의 `SecureString`에서 읽는다. 비밀값을 Git, 사용자 데이터, Terraform 상태에 넣지 않는다.

SSM 관리 권한도 함께 검토한다. [AmazonSSMManagedInstanceCore](https://docs.aws.amazon.com/aws-managed-policy/latest/reference/AmazonSSMManagedInstanceCore.html)에는 광범위한 파라미터 조회 권한이 있다. 인스턴스별로 필요한 파라미터만 허용하는 정책을 구성하고 진입 서버 역할로 앱 비밀값을 읽을 수 없는지 시험한다.

### 구현 후 확인할 순서

1. 더미 React에서 HTTPS로 `/health`를 호출한다. 공개 포트가 443뿐이며 인터넷에서 앱·DB·프록시에 직접 접근할 수 없는지 확인한다.
2. 앱을 1대에서 3대로 늘렸다가 1대로 줄인다. 새 서버의 이미지 다운로드, 자동 등록, 세션 유지, 요청 중복 방지와 정지 후 0대를 확인한다.
3. 같은 질문을 두 권한으로 시험해 비공개 조각이 검색·출처·모델 입력에 섞이지 않는지 확인한다. 미등록 기기와 만료된 작업의 결과 제출을 거부해야 한다.
4. 노트북 전원을 끈 상태에서 로컬 전용 질문을 보낸다. 외부 임베딩·생성 호출이 모두 0건이어야 한다. 공개 시연 질문은 외부 API로 정상 처리되는지 따로 확인한다.
5. DB 복원, 야간 종료, 다음 기동을 연습한다. 실제 메모리, 저장량과 첫 주 청구액을 확인해 남은 가동 시간을 조정한다.
