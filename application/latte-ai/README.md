# latte-ai の認証(`/debug` と WS)

## main クラスタへの反映順序

認証のマニフェストは ArgoCD 管理外のため、main クラスタを対象に手動で `kubectl apply` する。以下のコマンドはリポジトリのルートで実行する。

1. `latte` 名前空間に Secret `latte-debug-auth-secret` を `kubectl` で手動作成する。main クラスタには `BitwardenSecret` の CRD がない。

   ```bash
   c=$(bws secret get fa1bda94-641d-42c1-81c5-b50c00a23e48 --output json | jq -r .value)
   p=$(bws secret get 79384203-c51c-47fd-a188-b50c00a23e45 --output json | jq -r .value)
   kubectl -n latte create secret generic latte-debug-auth-secret --from-literal=cookie-secret="$c" --from-literal=proxy-secret="$p"
   ```

   BWS ID は `platform/latte-debug-proxy` の Terraform 出力を参照する。`cookie-secret` は `cookie_secret_bws_id`、`proxy-secret` は `proxy_secret_bws_id` に対応する。

2. `kubectl apply -f application/latte-ai/oauth2-proxy.yaml` を実行する。`kubectl -n latte rollout status deployment/latte-debug-auth` で起動を確認する。
3. `kubectl apply -f application/latte-ai/ingress.yaml` を実行する。先に Ingress を反映すると、認証プロキシが応答できるようになるまで `/debug` が HTTP 503 を返す。

## LLM・TTS・STT

設定は `--set` と既定値、API キーだけで決まる（ConfigMap は使わない）。

- **LLM**: `GEMINI_API_KEY`（Secret `latte-llm-keys` の `LATTE_OPENAI_API_KEY` に入っている Gemini のキー）があると `gemini` が自動で選ばれ、モデルは既定の `gemini-3.5-flash`
- **TTS**: `FISH_API_KEY`（同 Secret の `FISH_API_KEY`）があると `fish-audio` が自動で選ばれる。声のモデルは既定（現在は `s3-pro`。#426 の完了条件は `s2.1-pro` と書いているが、コードの既定が進んでいるので確認してから決める）
- **STT**: `latte-ai.yaml` の `--set` で Arc 向けの3件だけ渡す（`stt.provider=openvino-whisper`、`stt.device=gpu`、`stt.model=OpenVINO/whisper-small-int8-ov`）。OpenVINO は Intel Arc の GPU で動く。`LATTE_STT=none` のような切り替えは不要

適用前に `latte` 名前空間の Secret `latte-llm-keys` に、BWS の `GEMINI_API_KEY` を `LATTE_OPENAI_API_KEY`、BWS の `FISH_API_KEY` を `FISH_API_KEY` として登録する。`latte-ai.yaml` が本体コンテナの環境変数に両方を注入する。

イメージには Fish Audio 対応（`src/latte_ai/adapters/fish_audio.py`）と `--debug-ui-same-origin` が必要。`latte-ai.yaml` に指定するイメージは、その両方を含むビルドを使う。STT は OpenVINO の依存を含んだビルドを使う（`main-<sha>` タグ。Dockerfile の `--extra stt-openvino`）。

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
- 本体コンテナの `LATTE_AUTH_TOKEN`(Secret `latte-ai-auth`)は残す。未設定だと本体が `0.0.0.0` 待受を拒否して起動しないため。
- debug UI のトークン入力は、サイドカー `debug-html-rewrite`(nginx)が HTML を書き換えて不要にしている。latte-ai のコードは変えない。Service `latte-ai` の 8766 はサイドカー(8080)に向き、サイドカーが本体 `127.0.0.1:8766` へ中継しながら、`let WS_AUTH_TOKEN = "";` にトークンを入れ、`AUTH_TOKEN_REQUIRED` を `false` にする。UI はフォームを出さず、起動時に自動接続する。
- **トークンは配信される HTML に含まれる。** oauth2-proxy(Keycloak)の認証を通ったユーザーだけが取得できる。トークンは Secret から実行時に注入するので、Git には置かない。
- **non-browser クライアント(Unreal など)は Keycloak のセッション cookie を持たないため、接続できない。** 必要になったら、Bearer トークン対応(`--skip-jwt-bearer-tokens`)などを別途検討する。
