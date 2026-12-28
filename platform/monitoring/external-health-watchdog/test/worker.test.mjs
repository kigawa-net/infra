import assert from 'node:assert/strict';
import test from 'node:test';
import { runHealthCheck } from '../src/index.js';

const HEALTH_URL = 'https://admin.kigawa.net/health';
const WEBHOOK_URL = 'https://discord.example/webhook';

class FakeKV {
  constructor() {
    this.map = new Map();
  }
  async get(key, opts) {
    const value = this.map.get(key);
    if (value === undefined) return null;
    return opts?.type === 'json' ? JSON.parse(value) : value;
  }
  async put(key, value) {
    this.map.set(key, value);
  }
  async delete(key) {
    this.map.delete(key);
  }
}

function makeEnv(initialState) {
  const env = {
    HEALTH_URL,
    DISCORD_WEBHOOK_URL: WEBHOOK_URL,
    FAILURE_THRESHOLD: '3',
    STATE: new FakeKV(),
  };
  if (initialState) env.STATE.map.set('state', JSON.stringify(initialState));
  return env;
}

function makeFetch(healthOk) {
  const notifications = [];
  const fetchImpl = async (url, init) => {
    if (url === HEALTH_URL) {
      return { ok: healthOk.value, status: healthOk.value ? 200 : 503 };
    }
    if (url === WEBHOOK_URL) {
      notifications.push(JSON.parse(init.body).content);
      return { ok: true, status: 204 };
    }
    throw new Error(`unexpected fetch: ${url}`);
  };
  return { fetchImpl, notifications };
}

test('healthy: does nothing', async () => {
  const env = makeEnv();
  const { fetchImpl, notifications } = makeFetch({ value: true });
  await runHealthCheck(env, fetchImpl);
  assert.deepEqual(notifications, []);
  assert.equal(await env.STATE.get('state'), null);
});

test('fails below threshold: no notification', async () => {
  const env = makeEnv();
  const { fetchImpl, notifications } = makeFetch({ value: false });
  await runHealthCheck(env, fetchImpl);
  await runHealthCheck(env, fetchImpl);
  assert.deepEqual(notifications, []);
  assert.deepEqual(await env.STATE.get('state', { type: 'json' }), {
    failures: 2,
    notified: false,
  });
});

test('notifies once when failures reach the threshold, then not again', async () => {
  const env = makeEnv();
  const { fetchImpl, notifications } = makeFetch({ value: false });
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 1);
  assert.match(notifications[0], /3 分以上応答しません/);
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 1);
});

test('notifies recovery and resets state', async () => {
  const env = makeEnv();
  const ok = { value: false };
  const { fetchImpl, notifications } = makeFetch(ok);
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 1);
  ok.value = true;
  await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 2);
  assert.match(notifications[1], /復旧しました/);
  assert.equal(await env.STATE.get('state'), null);
});

test('recovers before the threshold: no notification and state is reset', async () => {
  const env = makeEnv();
  const ok = { value: false };
  const { fetchImpl, notifications } = makeFetch(ok);
  await runHealthCheck(env, fetchImpl);
  await runHealthCheck(env, fetchImpl);
  ok.value = true;
  await runHealthCheck(env, fetchImpl);
  assert.deepEqual(notifications, []);
  assert.equal(await env.STATE.get('state'), null);
});

test('a later outage after recovery notifies again', async () => {
  const env = makeEnv();
  const ok = { value: false };
  const { fetchImpl, notifications } = makeFetch(ok);
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  ok.value = true;
  await runHealthCheck(env, fetchImpl);
  ok.value = false;
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 3);
  assert.match(notifications[2], /応答しません/);
});

test('network error counts as a failure', async () => {
  const env = makeEnv();
  const notifications = [];
  const fetchImpl = async (url, init) => {
    if (url === HEALTH_URL) throw new Error('timeout');
    notifications.push(JSON.parse(init.body).content);
    return { ok: true, status: 204 };
  };
  for (let i = 0; i < 3; i++) await runHealthCheck(env, fetchImpl);
  assert.equal(notifications.length, 1);
});
