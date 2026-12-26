# `shared/` — 공용 네트워크와 저장소 (`INFRA-003`, `INFRA-004`)

`dev/`와 `demo/`를 매일 지워도 남아 있어야 하는 리소스 62개를 만듭니다. NAT Gateway와 ALB처럼 시간당 요금이 나가는 것은 `dev/`·`demo/`에서 만듭니다.

| 파일 | 만드는 것 |
| --- | --- |
| `network.tf`, `security_groups.tf` | VPC, 서브넷, 라우팅 테이블, S3 엔드포인트, 보안 그룹 |
| `dns_acm.tf` | Route 53 호스팅 영역(월 $0.50), `<도메인>`과 `*.<도메인>` 인증서 |
| `storage_registry.tf` | 배포 번들·문서 S3 버킷, 백엔드 이미지 ECR(저장한 용량만큼 과금) |
| `observability.tf` | 이미지 다이제스트 파라미터, 14일 보관 로그 그룹, 경보 이메일 토픽 |

## 적용 방법

`bootstrap/`을 먼저 배포해 State 버킷이 있어야 하고, 사용할 도메인을 정해야 합니다.

### 1. 초기화

```bash
cd shared
cp backend.hcl.example backend.hcl   # bucket과 region을 bootstrap 출력값으로 수정
terraform init -backend-config=backend.hcl

export TF_VAR_domain_name="example.com"         # app. api. 없이 도메인만
export TF_VAR_alert_email="alert@example.com"   # 경보를 받을 이메일
```

`backend.hcl`에는 AWS 계정 ID가 들어가므로 커밋하지 않습니다.

### 2. 도메인 연결

인증서는 도메인이 Route 53을 가리켜야 발급됩니다. 호스팅 영역만 먼저 만들어 네임서버를 등록합니다.

```bash
terraform apply -target=aws_route53_zone.main
terraform output route53_name_servers
```

출력된 네임서버 4개를 도메인을 구입한 사이트에 등록하고, `dig +short NS example.com`에 같은 값이 나올 때까지 기다립니다.

Route 53에서 도메인을 샀다면 호스팅 영역이 이미 있습니다. 새로 만들지 말고 가져온 뒤 3단계로 넘어갑니다.

```bash
terraform import aws_route53_zone.main <호스팅 영역 ID>
```

### 3. 전체 적용

```bash
terraform plan
terraform apply
```

- 인증서가 발급될 때까지 `apply`가 기다립니다. 오래 멈춰 있으면 2단계의 네임서버를 다시 확인합니다.
- AWS가 보낸 구독 확인 메일의 링크를 눌러야 경보를 받을 수 있습니다.

### 4. 비밀값 입력

비밀값은 Terraform State에 남지 않도록 CLI로 넣습니다. `dev`와 `demo`에 각각 `grafana_admin_password`와 `discord_webhook_url`이 필요합니다.

```bash
read -rs SECRET   # 값을 붙여 넣고 Enter. 화면과 명령 기록에 남지 않습니다.
aws ssm put-parameter --region ap-southeast-2 --type SecureString \
  --name /korus/dev/grafana_admin_password --value "$SECRET"
unset SECRET
```

값을 바꿀 때는 `--overwrite`를 붙입니다.

### 서울로 전환할 때

서울의 State 버킷으로 `backend.hcl`을 바꾸고 `aws_region = "ap-northeast-2"`를 지정합니다. 기존 리소스는 옮겨지지 않고 서울에 새로 생깁니다. 호스팅 영역도 새로 생기므로 네임서버를 다시 등록합니다.

## AWS 접속 없이 검증

```bash
terraform init -backend=false
terraform validate
terraform test
```

## 다음 작업에서 지킬 것

- **NAT 경로:** `app_route_table_ids`에 별도 `aws_route`로 추가합니다. `network.tf`의 라우팅 테이블에 `route` 블록을 쓰면 `dev/`가 만든 경로를 지웁니다.
- **S3 버킷:** 앱 서브넷에서 다른 버킷을 쓰려면 `network.tf`의 S3 엔드포인트 정책에도 추가합니다.
- **비밀값:** `aws_ssm_parameter`로 만들지 않습니다. 앱 서버 역할에는 `/korus/dev/*` 전체가 아니라 필요한 파라미터만 이름으로 허용합니다. 전체를 허용하면 Grafana 암호와 웹훅 주소까지 읽을 수 있습니다.
- **경보 토픽:** `alias/aws/sns`로 암호화하면 [CloudWatch가 경보를 보내지 못합니다](https://repost.aws/knowledge-center/cloudwatch-configure-alarm-sns). 암호화가 필요해지면 고객 관리 KMS 키를 씁니다.
