# `shared/` — 공용 네트워크 (`INFRA-003`)

프로젝트 기간 동안 유지하는 VPC, 서브넷, 라우팅 테이블, S3 엔드포인트, 보안 그룹을 만듭니다. 이 단계의 리소스 36개에는 시간당 요금이 없습니다. NAT Gateway와 ALB는 `dev/`·`demo/`에서 만듭니다.

## 적용 방법

`bootstrap/`을 먼저 배포해 State 버킷이 있어야 합니다.

```bash
cd shared
cp backend.hcl.example backend.hcl   # bucket과 region을 bootstrap 출력값으로 수정
terraform init -backend-config=backend.hcl
terraform plan
terraform apply
```

- 기본 리전은 시드니입니다. 서울로 전환할 때는 서울의 State 버킷으로 `backend.hcl`을 바꾸고 `aws_region = "ap-northeast-2"`를 지정합니다. 기존 VPC는 옮겨지지 않고 서울에 새로 생깁니다.
- `backend.hcl`에는 AWS 계정 ID가 들어가므로 커밋하지 않습니다.

## AWS 접속 없이 검증

```bash
terraform init -backend=false
terraform validate
terraform test
```

## 다음 작업에서 지킬 것

- **NAT 경로:** `app_route_table_ids`에 별도 `aws_route`로 추가합니다. `network.tf`의 라우팅 테이블에 `route` 블록을 쓰면 `dev/`가 만든 경로를 지웁니다.
- **S3 버킷 이름:** `deploy_bucket_name`, `docs_bucket_name` 출력값과 같아야 합니다. 앱 서브넷에서 다른 버킷을 쓰려면 S3 엔드포인트 정책에도 추가합니다.
