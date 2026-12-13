import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Trend } from 'k6/metrics';

// Counter khusus fase pembelian (POST /api/v1/buy/...)
const successOrders = new Counter('flashsale_http_200');
const outOfStock = new Counter('flashsale_http_409');
const serverErrors = new Counter('flashsale_http_5xx');
const networkErrors = new Counter('flashsale_net_err_0');
const preconnectErrors = new Counter('flashsale_preconnect_err');
const tcpReused = new Counter('flashsale_tcp_reused');

// Trend khusus fase pembelian (murni tanpa waktu pre-connect)
const buyDuration = new Trend('flashsale_buy_duration', true);
const buyElapsedMs = new Trend('flashsale_buy_elapsed_ms', true);

const SCENARIO_ENDPOINT = __ENV.ENDPOINT || 'redis-lua';
const VUS = parseInt(__ENV.VUS || '1000', 10);

// Laju pre-connect ~250-333 koneksi TCP baru/detik (aman di bawah batas backlog Windows 11 Client)
const PRECONNECT_MS = Math.max(2000, VUS * 3);

let loggedError = false;

export const options = {
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)'],
  scenarios: {
    flash_sale_spike: {
      executor: 'per-vu-iterations',
      vus: VUS,
      iterations: 1,
      maxDuration: '2m',
    },
  },
};

export function setup() {
  // Barrier dibuka 1 detik setelah seluruh VU selesai membuka koneksi Keep-Alive
  return {
    preconnectMs: PRECONNECT_MS,
    barrierEpochMs: Date.now() + PRECONNECT_MS + 1000,
  };
}

export default function (data) {
  // 1. Fase Pre-Connect bertahap untuk membuka soket HTTP Keep-Alive per VU
  const staggerMs = ((__VU - 1) / VUS) * data.preconnectMs;
  if (staggerMs > 0) {
    sleep(staggerMs / 1000);
  }

  const pingRes = http.get('http://127.0.0.1:8080/api/v1/ping', {
    timeout: '10s',
    tags: { phase: 'preconnect' },
  });
  if (pingRes.status !== 200) {
    preconnectErrors.add(1);
  }

  // 2. Sinkronisasi di titik barrier agar seluruh VU menembak bersamaan
  const waitMs = data.barrierEpochMs - Date.now();
  if (waitMs > 0) {
    sleep(waitMs / 1000);
  }

  // 3. Fase Tembakan Serentak (Thundering Herd) di atas soket Keep-Alive
  const url = `http://127.0.0.1:8080/api/v1/buy/${SCENARIO_ENDPOINT}`;
  const payload = JSON.stringify({
    user_id: `user-${__VU}-${__ITER}`,
    product_id: 1,
    qty: 1,
  });

  const res = http.post(url, payload, {
    headers: { 'Content-Type': 'application/json' },
    timeout: '30s',
    tags: { phase: 'buy' },
  });

  const elapsed = Math.max(1, Date.now() - data.barrierEpochMs);
  buyElapsedMs.add(elapsed);
  buyDuration.add(res.timings.duration);

  if (res.status !== 0 && res.timings.connecting === 0) {
    tcpReused.add(1);
  }

  if (res.status === 200) {
    successOrders.add(1);
  } else if (res.status === 409) {
    outOfStock.add(1);
  } else if (res.status === 0) {
    networkErrors.add(1);
    if (!loggedError) {
      loggedError = true;
      console.error(`[NET ERR status=0] ${res.error}`);
    }
  } else {
    serverErrors.add(1);
    if (!loggedError) {
      loggedError = true;
      console.error(`[HTTP ${res.status}] body=${res.body}`);
    }
  }

  check(res, {
    'valid business response (200 or 409)': (r) => r.status === 200 || r.status === 409,
  });
}