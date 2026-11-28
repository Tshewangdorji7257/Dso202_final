import http from 'k6/http';
import { check, fail, sleep } from 'k6';

const base = (__ENV.BASE_URL || 'http://localhost:8080').replace(/\/$/, '');
const headers = { 'Content-Type': 'application/json' };
const surge = Number(__ENV.SURGE_VUS || 80);
const pause = Number(__ENV.THINK_TIME || 0.4);

export const options = {
  scenarios: {
    surge: {
      executor: 'ramping-vus',
      startVUs: 1,
      stages: [
        { duration: __ENV.RAMP_UP || '30s', target: surge },
        { duration: __ENV.SURGE_HOLD || '2m30s', target: surge },
        { duration: __ENV.RAMP_DOWN || '20s', target: 0 }
      ],
      gracefulRampDown: '10s'
    }
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    checks: ['rate>0.99']
  }
};

export function setup() {
  const response = http.post(`${base}/api/auth/login`, JSON.stringify({
    email: __ENV.TEST_EMAIL || 'student1@example.test',
    password: __ENV.TEST_PASSWORD || 'DemoPass2026!'
  }), { headers, responseCallback: http.expectedStatuses(200) });
  if (!check(response, { 'student login succeeded': res => res.status === 200 })) {
    fail(`Login failed with HTTP ${response.status}`);
  }
  const token = response.json('token');
  if (!token) fail('Login response did not contain a token');
  return { token, runId: __ENV.TEST_RUN_ID || String(Date.now()) };
}

export default function ({ token, runId }) {
  const response = http.post(`${base}/api/complaints`, JSON.stringify({
    title: `HPA demo ${runId} VU ${__VU} iteration ${__ITER}`,
    description: 'Synthetic complaint for the local autoscaling demo.',
    categoryId: 1
  }), {
    headers: { ...headers, Authorization: `Bearer ${token}` },
    responseCallback: http.expectedStatuses(201),
    tags: { name: 'create-complaint' },
    timeout: '15s'
  });
  check(response, { 'complaint created': res => res.status === 201 });
  sleep(pause);
}
