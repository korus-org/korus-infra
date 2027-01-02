// 부하 시험 전에 대상이 정상인지 확인합니다.
//   k6 run -e BASE_URL=https://api.example.com loadtest/k6/smoke.js
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE_URL = __ENV.BASE_URL;
if (!BASE_URL) throw new Error('BASE_URL을 지정하세요.');

export const options = {
  vus: 1,
  duration: '30s',
  thresholds: {
    checks: ['rate==1'],
    http_req_failed: ['rate==0'],
  },
};

export default function () {
  check(http.get(`${BASE_URL}/health`), { 'health 200': (r) => r.status === 200 });
  sleep(1);
}
