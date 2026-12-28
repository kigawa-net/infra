# external-health-watchdog (Cloudflare Worker)

k8s-system#220: クラスタの外(Cloudflare)から `https://admin.kigawa.net/api/watchdog/health` を
1分ごとに確認し、連続して失敗したら Discord へ通知する外部死活監視。

## なぜ必要か

クラスタ内の `admin-panel` は Alertmanager の Watchdog ping が止まったときに
Discord へ通知する(kigawa-net/admin-panel PR #25)。しかし admin-panel 自体・
クラスタ・イングレス経路が落ちていると、その通知も出ない。Cloudflare の cron から
公開 URL を叩くことで、クラスタの完全停止も検知できる最後の砦とする。

監視先は admin-panel の `GET /api/watchdog/health`(認証なし、admin-panel PR #35)。
Watchdog の ping が新鮮なら 200 `{"status":"ok"}`、stale・未設定・DB 異常なら 503 を返す。
この 1 エンドポイントで「admin-panel が生きているか」だけでなく「Watchdog の ping が
届き続けているか」も外から確認できるため、admin-panel の Discord 通知が壊れた場合
(過去に issue #183 の RBAC 移行で watchdog webhook のルートが消えた事例がある)の
保険にもなる。

- Prometheus/Alertmanager だけ停止 → admin-panel の Watchdog 通知
- admin-panel/クラスタ/経路が停止 → この Worker の外形監視
- admin-panel の Watchdog 通知が壊れた → この Worker の 503 検知

## 動作

- `* * * * *` (毎分) に `HEALTH_URL` (`https://admin.kigawa.net/api/watchdog/health`) を GET し、
  HTTP 2xx なら正常。ネットワークエラー・タイムアウト(10秒)も失敗扱い
- 失敗が `FAILURE_THRESHOLD`(既定 3 = 約3分)連続したら Discord へ1回だけ通知
- 復旧したら復旧通知を1回出して状態をリセット
- 状態は KV namespace `STATE` の `state` キーに保存
  (`{"failures":n,"notified":bool}`、正常時はキーを消す)
- 通知先は Worker secret `DISCORD_WEBHOOK_URL`(Alertmanager の discord receiver と同じ Webhook)
- `workers_dev: false` で公開ルートは持たない(cron 専用)

## デプロイ

```bash
cd platform/monitoring/external-health-watchdog
export CLOUDFLARE_ACCOUNT_ID=e9f30fd43ef4cc3d46050e34dad5c811
export CLOUDFLARE_API_TOKEN=...   # Workers Scripts Edit 権限(~/.profile のもの)
npx wrangler deploy
```

初回のみ KV namespace を作成し、`wrangler.jsonc` の `kv_namespaces[].id` に書く:

```bash
npx wrangler kv namespace create STATE
```

通知先の設定(値は `kigawa01/k8s-system` の `prometheus/prometheus.yml` の
discord receiver と同じ):

```bash
npx wrangler secret put DISCORD_WEBHOOK_URL
```

## テスト

```bash
node --test
```

`src/index.js` の `runHealthCheck(env, fetchImpl)` に偽の KV と fetch を渡して、
閾値未満では通知しない・閾値で1回だけ通知・復旧通知とリセット・再発火を検証する。

## 変更したら

`src/index.js` を変えたら `wrangler deploy` し、次回の cron 実行後に
Cloudflare の Workers Logs で `healthUrl` のログを確認する。
Cron Trigger の追加・変更は Cloudflare 全体へ最大15分ほどで反映される
(それまで実行が飛ぶことがある)。
