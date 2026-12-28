// k8s-system#220: クラスタの外(Cloudflare)から admin-panel の /health を確認し、
// 連続して失敗したら Discord へ通知する外部死活監視。
//
// クラスタ内の admin-panel は Alertmanager の Watchdog ping が止まったときに
// Discord へ通知するが、admin-panel 自体・クラスタ・イングレス経路が落ちていると
// その通知も出ない。Cloudflare の cron から公開 URL を叩くことで、クラスタの
// 完全停止も検知できる最後の砦とする。
const STATE_KEY = 'state';

export async function runHealthCheck(env, fetchImpl = fetch) {
  const threshold = Number(env.FAILURE_THRESHOLD || '3');
  const state = (await env.STATE.get(STATE_KEY, { type: 'json' })) || {
    failures: 0,
    notified: false,
  };

  let healthy = false;
  try {
    const res = await fetchImpl(env.HEALTH_URL, {
      signal: AbortSignal.timeout(10_000),
    });
    healthy = res.ok;
  } catch (e) {
    healthy = false;
  }
  console.log(
    JSON.stringify({
      healthUrl: env.HEALTH_URL,
      healthy,
      failuresBefore: state.failures || 0,
      notifiedBefore: state.notified,
    }),
  );

  if (healthy) {
    if (state.notified) {
      await notify(env, fetchImpl, `✅ 外形監視: ${env.HEALTH_URL} が復旧しました。`);
    }
    if (state.failures > 0 || state.notified) {
      await env.STATE.delete(STATE_KEY);
    }
    return;
  }

  state.failures = (state.failures || 0) + 1;
  if (!state.notified && state.failures >= threshold) {
    await notify(
      env,
      fetchImpl,
      `🚨 外形監視: ${env.HEALTH_URL} が ${threshold} 分以上応答しません。` +
        `クラスタ/管理パネル/経路の障害の可能性があります(Cloudflare からの確認)。`,
    );
    state.notified = true;
  }
  await env.STATE.put(STATE_KEY, JSON.stringify(state));
}

async function notify(env, fetchImpl, content) {
  if (!env.DISCORD_WEBHOOK_URL) return;
  const res = await fetchImpl(env.DISCORD_WEBHOOK_URL, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ content }),
  });
  if (!res.ok) {
    throw new Error(`Discord webhook returned HTTP ${res.status}`);
  }
}

export default {
  async scheduled(event, env, ctx) {
    await runHealthCheck(env);
  },
};
