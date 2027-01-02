// 초당 요청 수를 올렸다가 유지한 뒤 내려 ASG 증설과 축소를 관찰합니다.
//   k6 run -e BASE_URL=https://api.example.com -e TARGET_PATH=/api/... -e PEAK_RPS=30 loadtest/k6/scale.js
import http from 'k6/http';
import { check } from 'k6';

const BASE_URL = __ENV.BASE_URL;
const TARGET_PATH = __ENV.TARGET_PATH;
const PEAK_RPS = Number(__ENV.PEAK_RPS || 30);

// /health는 CPU를 거의 쓰지 않아 기본값을 두지 않고 시험할 API를 직접 받습니다.
if (!BASE_URL || !TARGET_PATH) throw new Error('BASE_URL과 TARGET_PATH를 지정하세요.');

export const options = {
  scenarios: {
    scale: {
      // 응답이 느려져도 정해진 속도로 요청을 보냅니다.
      executor: 'ramping-arrival-rate',
      startRate: 1,
      timeUnit: '1s',
      preAllocatedVUs: 50,
      maxVUs: 500,
      stages: [
        { duration: '3m', target: PEAK_RPS },
        { duration: '12m', target: PEAK_RPS },
        { duration: '1m', target: 1 },
        { duration: '2m', target: 1 },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    http_req_duration: ['p(95)<500'],
  },
};

export default function () {
  check(http.get(`${BASE_URL}${TARGET_PATH}`), { 'status 200': (r) => r.status === 200 });
}
