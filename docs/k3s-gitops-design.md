# k3s·GitOps 전환 설계

2027-01-02 · [이슈 #61](https://github.com/korus-org/korus-infra/issues/61) · 구현 전

앱 서버를 Docker Compose에서 k3s로 옮기고 Helm, HPA, External Secrets Operator(ESO), ArgoCD, k6를 도입하는 설계다. **현재 ASG 구성을 먼저 배포해 기준값을 잰 뒤 `dev/`에만 k3s를 적용하고, 비교 결과로 `demo/` 적용 여부를 정한다.**

기준 아키텍처는 [KORUS RAG 인프라 설계](rag-infrastructure.md)다. 이 문서는 앱 서버와 배포 방식의 변경만 다룬다.

## 1. 목표와 한계

| 얻는 것 | 얻지 못하는 것 |
| --- | --- |
| Git 기록으로 배포하고 되돌리기 | 서버나 가용 영역(AZ) 장애에 대한 가용성 |
| 부하에 따른 Pod 자동 확장 | 서버 한 대를 넘는 처리 용량 |
| 수동으로 바꾼 설정의 자동 복구 | 운영 부담과 비용 절감 |

1단계의 k3s 서버는 한 대다. HPA는 그 서버의 2 vCPU를 나눠 쓸 Pod를 늘릴 뿐 서버를 늘리지 않는다. 2단계([#73](https://github.com/korus-org/korus-infra/issues/73))에서 워커를 붙이면 용량이 늘고 워커 장애를 견딜 수 있지만, 관리 서버는 계속 한 대다. 위 표는 1단계 기준이다.

## 2. 결정 사항

| 항목 | 결정 | 이유 |
| --- | --- | --- |
| 실행 방식 전환 | `app_runtime` 변수, 기본값 `compose` | 검증 전에는 기존 구성을 기본으로 둔다. |
| Pod·Service 대역 | `10.52.0.0/16`, `10.53.0.0/16` | k3s의 [기본 Pod 대역](https://docs.k3s.io/cli/server) `10.42.0.0/16`이 VPC와 같다. |
| 서버 | `t3.medium` 1대, 암호화 gp3 16GB | ArgoCD와 ESO까지 실행할 메모리와 이미지 공간이 필요하다. |
| CPU 크레딧 | k3s 서버만 `unlimited` | T3는 [시작 크레딧을 받지 않아](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/burstable-performance-instances-standard-mode-concepts.html) `standard`로는 부팅 때 합계 0.4 vCPU만 쓸 수 있다. |
| ASG 대수 | 서버용 `1·1·1` | 서버용 ASG를 늘리면 서로 독립된 클러스터가 된다. 서버 자동 복구에만 쓴다. |
| 워커 (2단계) | 별도 ASG, 고정 1~2대, `t3.small` | k3s 에이전트로 같은 클러스터에 붙는다. Cluster Autoscaler는 넣지 않는다. |
| 상태 검사 유예 | 900초로 시작해 실측 후 조정 | 현재 300초 안에 앱이 뜨지 않으면 서버 교체가 반복된다. |
| 외부 연결 | k3s ServiceLB로 호스트 8000 포트 사용, Traefik 비활성화 | 기존 ALB와 `tg-app`을 그대로 쓴다. |
| ArgoCD | 일반 설치에서 불필요한 구성 비활성화 | [코어 설치](https://argo-cd.readthedocs.io/en/stable/operator-manual/installation/)에는 API 서버와 웹 UI가 없다. |
| 배포 선언 | 별도 저장소 `korus-gitops` | 앱 배포가 인프라 `main`의 PR·Terraform 검사와 섞이지 않는다. |
| 이미지 지정 | 태그 대신 다이제스트 | 지금의 배포 방식과 같고, 실행 중인 이미지를 정확히 알 수 있다. |
| 모니터링 서버 | 기존 EC2와 SSM 배포 유지 | 앱 클러스터가 멈춰도 지표와 로그를 볼 수 있다. |

버전은 구현할 때 확인해 고정한다.

## 3. 구성

```mermaid
flowchart TB
    user["사용자 · k6"] -->|HTTPS 443| alb["ALB"]
    backend["korus-backend Actions"] -->|이미지| ecr["ECR"]
    backend -->|다이제스트 커밋| gitops["korus-gitops"]

    subgraph node["앱 EC2 · ASG 1·1·1 · k3s"]
        lb["ServiceLB :8000"] --> pods["FastAPI Pod 1~4개"]
        hpa["HPA"] -.-> pods
        argo["ArgoCD"] -.->|배포| pods
        eso["ESO"] -.->|Secret| pods
        alloy["Alloy"]
    end

    alb -->|HTTP 8000| lb
    argo -->|변경 감지| gitops
    eso --> ssm["Parameter Store"]
    ecr --> node
    pods -->|5432| rds["RDS · 기본 꺼짐"]
    alloy -->|지표 9090 · 로그 3100| mon["모니터링 EC2"]
```

### 저장소별 역할

| 저장소 | 담당 | 반영 |
| --- | --- | --- |
| `korus-infra` | VPC, ALB, RDS, IAM, ASG·EC2, k3s와 ArgoCD 최초 설치 | Terraform |
| `korus-backend` | 앱 코드, 테스트, 이미지 빌드, 모니터링 서버 설정 | GitHub Actions |
| [`korus-gitops`](https://github.com/korus-org/korus-gitops) | Helm 차트, 환경별 설정, 이미지 다이제스트, HPA, `ExternalSecret` | ArgoCD |

AWS 자원은 `korus-infra`, 클러스터 안에서 실행되는 것은 `korus-gitops`에 둔다. 기존 시스템 측정과 작업이 섞이지 않도록 차트는 처음부터 `korus-gitops`에서 작성한다.

### 현재 자산의 변경 범위

| 대상 | 변경 |
| --- | --- |
| `bootstrap/`, `nat/`, `alb/`, `rds/` | 없음 |
| `shared/` | `sg-app → sg-monitor` TCP 9090의 수신·송신 규칙 2개 |
| `env_stack/app/` | `compose`용으로 유지 |
| `env_stack/k3s/` | 신규 |
| `env_stack/monitoring/` | 서버는 유지하고 Prometheus 수집 방식을 전환 |
| `korus-backend` | 배포 워크플로, Prometheus·Alloy 설정, `FORWARDED_ALLOW_IPS` |

### 2단계: 워커 추가

[#73](https://github.com/korus-org/korus-infra/issues/73). 1단계가 동작한 뒤 진행하며, 끝내지 못하면 1단계 구성으로 발표한다.

```mermaid
flowchart TB
    alb["ALB · tg-app"] -->|8000| server
    alb -->|8000| worker
    subgraph server["서버 · ASG 1·1·1"]
        cp["k3s 관리 · ArgoCD"]
        p1["FastAPI Pod"]
    end
    subgraph worker["워커 · ASG 1~2대"]
        p2["FastAPI Pod"]
    end
    worker -->|6443 접속| server
    server -.->|토큰·사설 IP 기록| ssm["Parameter Store"]
    ssm -.->|읽기| worker
```

| 항목 | 설계 |
| --- | --- |
| 참가 | 서버가 접속 토큰(`SecureString`)과 사설 IP를 Parameter Store에 쓰고, 워커가 부팅할 때 읽는다. |
| 권한 | 쓰기는 서버 역할, 읽기는 워커 역할에만 준다. Pod는 IMDS로 이 권한을 쓸 수 없게 한다. |
| 통신 | `sg-app` 내부에서 [TCP 6443, UDP 8472, TCP 10250](https://docs.k3s.io/installation/requirements)을 허용한다. |
| 분산 | `topologySpreadConstraints`로 Pod를 서버에 나눠 놓는다. |
| 확장 | 워커 수는 변수로 고정한다. Pod 수만 HPA가 조절하며 최대 수는 실측으로 다시 정한다. |
| 교체 | 사라진 워커의 노드를 정리한다. 서버가 교체되면 토큰과 주소가 바뀌므로 워커도 다시 붙여야 한다. |

## 4. 구현할 때 지킬 것

### 네트워크

- 기본 대역을 쓰면 첫 노드의 Pod 대역(`10.42.0.0/24`)에 VPC DNS 주소(`10.42.0.2`)가 들어간다. DNS와 RDS·Loki 연결이 깨질 수 있으므로 대역이 겹치면 Terraform이 실패하게 한다.
- 백엔드의 `FORWARDED_ALLOW_IPS`는 지금 `10.42.0.0/16`이다. k3s에서는 앱이 보는 접속 주소가 달라지므로 Pod 대역에 맞춘다. 맞지 않으면 리다이렉트가 `http://`로 나갈 수 있다.
- [로컬 LLM 연동안](https://github.com/korus-org/korus-infra/pull/60)은 앱 서버에 Tailscale을 설치한다. 함께 적용하면 Pod에서 Tailscale 경로를 쓸 수 있는지 따로 확인한다.

### 확장

- [`replicas`를 Git에 적지 않는다.](https://argo-cd.readthedocs.io/en/release-1.8/user-guide/best_practices/) 적으면 HPA가 바꾼 Pod 수를 ArgoCD가 되돌릴 수 있다.
- CPU 요청량 100m에 목표 60%면 0.06 코어만 써도 확장한다. 250m에서 시작해 실측으로 정한다.
- 파일 저장은 S3만 쓴다. `local`이면 Pod마다 파일이 달라지고 교체할 때 사라진다.
- `/health`는 CPU를 거의 쓰지 않으므로 확장 시험에 쓰지 않는다.

### 비밀값과 권한

- 지금은 `server-deploy.sh`가 파라미터 이름을 대문자 환경 변수로 바꾸고 CORS 기본값도 넣는다. k3s에서는 이 처리가 없으므로 `ExternalSecret`과 values에 하나씩 적는다.
- Secret이 바뀌어도 환경 변수로 읽는 Pod에는 반영되지 않는다. 재시작 방법을 함께 정한다.
- 별도 제한이 없으면 모든 Pod가 EC2의 IAM 역할을 쓸 수 있다. NetworkPolicy로 IMDS 접근을 필요한 Pod로 좁힌다. 앱이 S3에 접근할 방법도 이때 함께 정한다.
- ArgoCD 웹 UI는 ALB에 연결하지 않고 SSM 포트 포워딩으로만 접속한다.
- `korus-gitops`에는 비밀값을 넣지 않고 Parameter Store의 이름만 적는다. AWS 계정 ID가 들어간 ECR 주소와 버킷 이름도 적지 않고 배포할 때 전달한다.

### 지표와 로그

- Pod가 여러 개일 때 서버의 8000 포트를 수집하면 매번 다른 Pod가 응답한다. Alloy가 Pod별로 모아 Prometheus에 보낸다.
- 기존 EC2 태그 수집을 함께 켜 두면 중복 집계되므로 k3s에서는 끈다.
- 현재 Alloy 설정은 Docker 로그 형식 전용이다. containerd 형식으로 새로 작성하되, 비밀값이 섞일 수 있는 비 JSON 로그를 버리는 규칙은 유지한다.

### 배포와 되돌리기

1. `korus-backend`의 `main`에 병합하면 이미지를 ECR에 올린다.
2. Actions가 GitHub App 권한으로 `korus-gitops`의 다이제스트를 수정한다.
3. ArgoCD가 변경을 감지해 새 Pod가 정상이 된 뒤 이전 Pod를 내린다.
4. 문제가 있으면 `korus-gitops`의 커밋을 되돌린다.

k3s 자체에 문제가 있으면 `app_runtime = "compose"`로 되돌린다. 새 서버를 부팅해야 하므로 걸리는 시간을 실측한다. Compose는 `backend_image_digest`를 읽으므로 GitOps로 배포할 때도 이 값을 함께 기록한다.

## 5. ASG와 비교

| 항목 | 현재 ASG | k3s |
| --- | --- | --- |
| 부하 시 확장 | 증설 정책이 없어 늘지 않음 ([#63](https://github.com/korus-org/korus-infra/issues/63)에서 추가) | Pod 1~4개 |
| 늘어나는 용량 | 서버 최대 3대 | 서버 1대 안에서 분배 |
| 앱 프로세스 장애 | Docker가 재시작 | Pod 재시작, 여러 개면 나머지가 응답 |
| 서버 장애 | 새 서버에서 앱 기동 | 새 서버에서 k3s, ArgoCD, ESO, 앱을 차례로 기동 |
| AZ 장애 | 2대 이상이면 대응 가능 | 새 서버가 뜰 때까지 중단 |
| 배포·롤백 | SSM 스크립트 | Git 커밋 |
| 운영 부담 | 낮음 | 높음 |

### 비용

시드니, 4시간 × 20일과 연속 168시간을 더한 248시간 기준 추정치다.

| 구성 | RDS 끔, 세전 | RDS 끔, 부가세 포함 | RDS 켬, 부가세 포함 |
| --- | ---: | ---: | ---: |
| ASG (`t3.micro` 1대) | $38.9 | $42.8 | $50.8 |
| k3s (`t3.medium` 1대) | $49.0 | $53.9 | $61.9 |

2단계에서 발표 주간 168시간만 켠 추정치다(부가세 포함, RDS 끔).

| 구성 | 비용 |
| --- | ---: |
| k3s 서버 1대 | $33.9 |
| 서버 1대 + `t3.small` 워커 1대 | $39.2 |
| 서버 1대 + `t3.small` 워커 2대 | $44.4 |

```text
시간당 비용(USD) = 앱 EC2 + 모니터링 0.0264 + NAT 0.059 + ALB 0.0252 + 공인 IPv4 0.015 + LCU 0.0008 + 디스크 GB × 0.096 ÷ 730
RDS 시간당 비용(USD) = 0.025 + 20 × 0.138 ÷ 730 + 0.40 ÷ 730
합계(USD) = 248 × 시간당 비용 + 공통 비용 3.47
앱 EC2: t3.micro 0.0132, t3.medium 0.0528 / 디스크: ASG 24GB, k3s 32GB
```

- 단가는 [기존 설계의 조회값](rag-infrastructure.md#단가와-재계산)을 썼다. `t3.medium`은 `t3.micro`의 4배로 계산했으므로 적용 전에 다시 조회한다.
- NAT·ALB의 시간 올림, 생성·삭제에 걸리는 시간, 추가 CPU 크레딧, 매일 이미지를 받는 NAT 처리 요금은 빠져 있다.
- 월 $45 Budgets는 알림만 보내고 지출을 막지 않는다. k3s를 적용하기 전에 기준 금액을 다시 정한다.

## 6. 작업 순서

| 순서 | 코드 | 이슈 | 작업 | 선행 | AWS 비용 |
| ---: | --- | --- | --- | --- | --- |
| 1 | `INFRA-009` | [#62](https://github.com/korus-org/korus-infra/issues/62) | `dev/`·`demo/` 분리와 생성·삭제 | `shared/` 적용 | 있음 |
| 2 | `INFRA-014` | [#63](https://github.com/korus-org/korus-infra/issues/63) | ASG 증설 정책과 k6 기준값 | #62 | 있음 |
| 3 | `INFRA-015` | [#64](https://github.com/korus-org/korus-infra/issues/64) | Helm 차트와 로컬 HPA | 없음 | 없음 |
| 4 | `INFRA-016` | [#65](https://github.com/korus-org/korus-infra/issues/65) | `korus-gitops`, ArgoCD, ESO 로컬 검증 | #64 | 없음 |
| 5 | `INFRA-017` | [#66](https://github.com/korus-org/korus-infra/issues/66) | k3s 서버 모듈과 전환 변수 | #62, #65 | 있음 |
| 6 | `INFRA-018` | [#67](https://github.com/korus-org/korus-infra/issues/67) | Pod 단위 지표·로그 | #66 | 있음 |
| 7 | `INFRA-019` | [#68](https://github.com/korus-org/korus-infra/issues/68) | 백엔드 배포를 GitOps로 연결 | #66 | 있음 |
| 8 | `INFRA-020` | [#69](https://github.com/korus-org/korus-infra/issues/69) | 비교 측정과 시연 구성 결정 | #63, #67, #68 | 있음 |
| 추가 | `INFRA-021` | [#73](https://github.com/korus-org/korus-infra/issues/73) | 워커 추가와 Pod 분산 | #66, #67 | 있음 |

#62와 #64는 서로 기다리지 않고 진행할 수 있다. 다만 같은 PC에서 k6 측정과 k3d 시험을 동시에 실행하지 않는다.

#### 부하와 야간 종료에 따른 변화

- [야간 자동 종료](rag-infrastructure.md)는 `dev/`만 삭제한다. 발표 주간의 `demo/`는 계속 켜 두므로 위 금액이 줄지 않는다.
- 부하를 받으면 ALB 처리량(LCU), 인터넷 데이터 전송, ASG가 늘린 서버 시간이 늘어난다.
- `unlimited` 서버는 기준 성능을 넘는 CPU에 [vCPU 시간당 $0.05](https://aws.amazon.com/ec2/pricing/on-demand/)가 붙는다. `t3.medium`을 168시간 내내 100%로 쓰면 최대 약 $13(세전)이다.
- 부하 시험 한 번(약 18분)의 추가 비용은 수 센트 수준으로 예상한다. 외부 AI API를 호출하는 경로를 시험하면 그 요금은 별도다.

### `demo/`에 적용하는 기준

아래를 모두 만족할 때만 k3s를 쓴다. 하나라도 만족하지 못하면 `demo/`는 `compose`로 운영하고 k3s는 `dev/`의 검증 결과로 소개한다.

- `dev/`를 3회 연속 새로 만들어 사람이 개입하지 않고 앱이 정상이 된다.
- 서버를 강제로 종료해도 앱까지 자동으로 복구된다.
- 메모리 최대 사용량이 80%를 넘지 않는다.
- k6 시험에서 실패율 1% 미만, p95 500ms 미만이다. p95 기준은 #63의 측정 결과에 맞춰 조정한다.
- `compose`로 되돌리는 절차를 실제로 해 보았다.
- 예상 비용이 팀이 정한 예산 안에 있다.

## 7. 아직 정하지 않은 것

| 항목 | 결정할 곳 |
| --- | --- |
| 부하 시험에 쓸 API | #63 |
| 비밀값 변경 시 Pod 재시작 방법 | #65 |
| ECR 주소와 버킷 이름 전달 방법 | #65 |
| 앱 Pod의 S3 접근 방법 | #66 |
| DB 마이그레이션 실행 시점 | #68 |
| k3s 적용 시 월 예산 | #69 이전 |
