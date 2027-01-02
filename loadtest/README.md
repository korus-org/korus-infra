# 부하 시험

앱 ASG의 증설 정책을 확인하고 기준값을 남긴다(`INFRA-014`, #63). `dev/` 환경이 배포된 뒤에 실행한다.

## 실행

```bash
k6 run -e BASE_URL=https://api.<도메인> loadtest/k6/smoke.js
k6 run -e BASE_URL=https://api.<도메인> -e TARGET_PATH=<시험할 경로> -e PEAK_RPS=30 loadtest/k6/scale.js
```

- `TARGET_PATH`에는 CPU를 쓰는 API를 넣는다. `/health`는 제외한다. 외부 AI 모델을 호출하는 API는 요금과 호출 한도를 먼저 확인한다.
- 같은 시나리오를 3회 실행한다. 회차 사이에는 서버가 1대로 돌아오고 CPU 크레딧이 비슷해질 때까지 기다린다.
- 축소는 시험이 끝난 뒤 15분 이상 걸릴 수 있다.

## 관찰

```bash
aws autoscaling describe-scaling-activities --auto-scaling-group-name korus-dev-app
aws cloudwatch get-metric-statistics --namespace AWS/EC2 --metric-name CPUCreditBalance \
  --dimensions Name=AutoScalingGroupName,Value=korus-dev-app \
  --start-time <시작> --end-time <끝> --period 300 --statistics Minimum
```

`standard` 모드는 크레딧이 없으면 CPU가 기준 성능으로 제한된다. CPU를 증설 지표로 쓸 때는 목표값에 도달하지 못해 증설되지 않을 수 있다.

## 결과

| 회차 | 기준·목표값 | PEAK_RPS | 증설 시작 | 3대 완료 | 처리 RPS | p95 | 실패율 | 최소 크레딧 | 비용 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | | | | | | | | | |
| 2 | | | | | | | | | |
| 3 | | | | | | | | | |
