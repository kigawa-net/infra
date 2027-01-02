# latte-ai の認証(`/debug` と WS)

## main クラスタへの反映順序

認証のマニフェストは ArgoCD 管理外のため、main クラスタを対象に手動で `kubectl apply` する。以下のコマンドはリポジトリのルートで実行する。

1. `latte` 名前空間に Secret `latte-debug-auth-secret` を `kubectl` で手動作成する。main クラスタには `BitwardenSecret` の CRD がない。

   ```bash
   c=$(bws secret get fa1bda94-641d-42c1-81c5-b50c00a23e48 --output json | jq -r .value)
   p=$(bws secret get 79384203-c51c-47fd-a188-b50c00a23e45 --output json | jq -r .value)
   kubectl --context prod -n latte create secret generic latte-debug-auth-secret --from-literal=cookie-secret="$c" --from-literal=proxy-secret="$p"
   ```

   BWS ID は `platform/latte-debug-proxy` の Terraform 出力を参照する。`cookie-secret` は `cookie_secret_bws_id`、`proxy-secret` は `proxy_secret_bws_id` に対応する。

2. `kubectl apply -f application/latte-ai/oauth2-proxy.yaml` を実行する。`kubectl --context prod -n latte rollout status deployment/latte-debug-auth` で起動を確認する。
3. `kubectl apply -f application/latte-ai/latte-ai.yaml -f application/latte-ai/service.yaml -f application/latte-ai/networkpolicy.yaml` を実行する。`kubectl --context prod -n latte rollout status deployment/latte-ai` で起動を確認する。
   - サイドカー `debug-html-rewrite` と Secret `latte-ai-auth`（`LATTE_AUTH_TOKEN`）は使わなくなる。反映後に残っていれば消す: `kubectl --context prod -n latte delete configmap latte-debug-html-rewrite && kubectl --context prod -n latte delete secret latte-ai-auth`
4. `kubectl apply -f application/latte-ai/ingress.yaml` を実行する。先に Ingress を反映すると、認証プロキシが応答できるようになるまで `/debug` が HTTP 503 を返す。

## LLM・TTS・STT

設定は `--set` と既定値、API キーだけで決まる（ConfigMap は使わない）。

- **LLM**: `GEMINI_API_KEY`（Secret `latte-llm-keys` の `LATTE_OPENAI_API_KEY` に入っている Gemini のキー）があると `gemini` が自動で選ばれ、モデルは既定の `gemini-3.5-flash`
- **TTS**: `FISH_API_KEY`（同 Secret の `FISH_API_KEY`）があると `fish-audio` が自動で選ばれる。声のモデルは既定（現在は `s3-pro`。#426 の完了条件は `s2.1-pro` と書いているが、コードの既定が進んでいるので確認してから決める）
- **STT**: `latte-ai.yaml` の `--set` で Arc 向けの3件だけ渡す（`stt.provider=openvino-whisper`、`stt.device=gpu`、`stt.model=OpenVINO/whisper-small-int8-ov`）。OpenVINO は Intel Arc の GPU で動く。`LATTE_STT=none` のような切り替えは不要

適用前に `latte` 名前空間の Secret `latte-llm-keys` に、BWS の `GEMINI_API_KEY` を `LATTE_OPENAI_API_KEY`、BWS の `FISH_API_KEY` を `FISH_API_KEY` として登録する。`latte-ai.yaml` が本体コンテナの環境変数に両方を注入する。

イメージには Fish Audio 対応（`src/latte_ai/adapters/fish_audio.py`）と `--debug-ui-same-origin` が必要。`latte-ai.yaml` に指定するイメージは、その両方を含むビルドを使う。STT は OpenVINO の依存を含んだビルドを使う（`main-<sha>` タグ。Dockerfile の `--extra stt-openvino`）。`main-9c7fb822` は latte-ai #1279（認証なし／audio-server 直結）を含む。

## clientSecret について

Keycloak の `latte-debug-proxy` は PUBLIC クライアントで、PKCE（S256）を使用するため、クライアントシークレットは検証されない。
oauth2-proxy は `clientSecret` が空だと起動しないため、`alpha.yaml` にはダミー値を設定する。

## 許可ユーザー

`oauth2-proxy.yaml` の ConfigMap `latte-debug-auth-config` の `data.emails.txt` に、Keycloak の `kigawa-net` レルムのユーザーの `email` を 1 行に 1 件ずつ記載する。

## リクエストの経路

Cloudflare → ionos HAProxy → prod クラスタの HAProxy Ingress（`kigawa-net-latte-dev` 名前空間）→ Service `latte-dev-svc` → EndpointSlice `192.168.1.242:80` → main クラスタの nginx Ingress（`latte` 名前空間）→ Service `latte-debug-auth`(oauth2-proxy)→ upstream。`/debug` は debug UI(`latte-ai:8766`)、それ以外の `/` は WS サーバー(`latte-ai:8765`、`proxyWebSockets: true`)へ流れる。

## 認証

`/debug` も WS(`/`)も、すべて oauth2-proxy の Keycloak 認証を通る。cookie は `--cookie-path=/` で両方に送られる。

- 未ログインのリクエストは、WS の upgrade も含めて 302(Keycloak へ)になる。
- **本体(latte-ai)はサーバー側の認証を持たない**（latte-ai #1279）。`serve --host 0.0.0.0` は「認証なし」の警告を出すだけで起動を拒否しない。`LATTE_AUTH_TOKEN` と `--auth-proxy-header` はない。debug UI はトークン入力を求めず、開くとそのまま接続する。**共有トークンを HTML に埋め込むサイドカー `debug-html-rewrite` も不要になり、削除した。**
- **本体へ直接つなげるのは認証プロキシだけ**（`networkpolicy.yaml`）。Service `latte-ai`(8765/8766) への到達は Pod `app: latte-debug-auth` だけに許し、プロキシを通らない経路をネットワークでも閉じる。CNI は Calico なので Policy は有効。
- **#540 の受入条件との差**: 「サーバー側で認証済みセッションに基づく認可」は、latte-ai が認証自体を持たなくなったため本体では行わない（2027-01-03 の判断）。認証・許可リスト・ログアウトの判定は oauth2-proxy（Keycloak + `emails.txt`）が行い、本体へは NetworkPolicy でプロキシ以外を届かせない。
- **non-browser クライアント(Unreal など)は Keycloak のセッション cookie を持たないため、接続できない。** 必要になったら、Bearer トークン対応(`--skip-jwt-bearer-tokens`)などを別途検討する。
- **ログアウト・権限剥奪**: cookie が無効になればプロキシが 302 を返し、本体へは届かない。直接アクセスも NetworkPolicy で塞がっている。全セッションを無効にしたいときは `latte-debug-auth-secret` の `cookie-secret` を替えて `latte-debug-auth` を再起動する
- kubelet のプローブは 8766 の `/debug/` への HTTP GET。TCP で 8765 を叩くと、WebSocket サーバーが空のハンドシェイクとして扱い、ログにトレースバックを出し続けていたため

## 適用後の確認（#540 の受入条件）

外部の経路は `docs/ingress-routing.md` の「確認の落とし穴」のとおり `--resolve` で Cloudflare を通して測る。

```bash
# 1. 未ログイン: 302 (Keycloak へ)
curl --resolve latte-dev.kigawa.net:443:<Cloudflare の IP> -s -o /dev/null -w '%{http_code}\n' https://latte-dev.kigawa.net/debug/
# 2. WebSocket のハンドシェイクも未ログインなら 302
curl --resolve latte-dev.kigawa.net:443:<Cloudflare の IP> -s -o /dev/null -w '%{http_code}\n' -H 'Connection: Upgrade' -H 'Upgrade: websocket' https://latte-dev.kigawa.net/
# 3. クラスタ内の別の Pod から本体へ直接つなげない (NetworkPolicy)
kubectl --context prod -n latte run np-check --rm -i --restart=Never --image=curlimages/curl:8.10.1 -- -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://latte-ai.latte.svc.cluster.local:8766/debug/
# 4. 本体のログに、ハンドシェイク失敗のトレースバックが出ていないこと
kubectl --context prod -n latte logs deployment/latte-ai -c latte-ai --tail=200 | grep -c 'Traceback'
```

ブラウザでの確認（受入条件の「ログアウト・権限剥奪・未認証・許可されないクライアント」）:

- 許可リストのユーザーでログインして `/debug/` を開き、トークンの入力を求められずに接続できること
- ログアウト（`/debug/oauth2/sign_out`）してから同じページを再読みすると 302 になること。ログアウト済みの cookie で WebSocket をつなごうとしてもつながらないこと
- 許可リスト外のユーザーは、Keycloak でログインできても 403 になること
- 許可リストから外したユーザーの既存の cookie で、次のリクエストが拒否されること（oauth2-proxy がリクエストごとに許可リストを再検証するかは、ここで確かめる。拒否されなければ、削除時に cookie-secret を替えて全セッションを無効にする運用にする）
