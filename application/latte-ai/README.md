# latte-ai の認証(`/debug` と WS)

## prod クラスタへの反映順序（#426 方針1・2026-12-24）

旧 main クラスタは 2026-12-10 に prod へ参加したときに無くなったため、prod クラスタの `latte` 名前空間へ直接移す。認証のマニフェストは ArgoCD 管理外のため、`kubectl --context prod` で手動適用する。以下はリポジトリのルートで実行する。

1. 名前空間と Secret を作る。`deployment.yaml`（Namespace だけ）を先に適用してから、Secret を4件作る。

   ```bash
   kubectl --context prod apply -f application/latte-ai/deployment.yaml

   # LLM・TTS のキー（.env と同じ値。あとで BWS に登録して、そこから作り直してよい）
   set -a; source /path/to/latte-ai/.env; set +a
   kubectl --context prod -n latte create secret generic latte-llm-keys \
     --from-literal=LATTE_OPENAI_API_KEY="$LATTE_GEMINI_API_KEY" \
     --from-literal=FISH_API_KEY="$FISH_API_KEY"

   # 認証プロキシ（cookie は 32バイトの base64、proxy は 16進のランダム値で新規生成）
   c=$(openssl rand -base64 32); ps=$(openssl rand -hex 16)
   kubectl --context prod -n latte create secret generic latte-debug-auth-secret \
     --from-literal=cookie-secret="$c" --from-literal=proxy-secret="$ps"

   # 本体の WS 認証トークン（新規生成。ブラウザには debug UI 経由で自動注入される）
   kubectl --context prod -n latte create secret generic latte-ai-auth \
     --from-literal=LATTE_AUTH_TOKEN="$(openssl rand -hex 24)"

   # Harbor の pull 認証（既存の Harbor 用 secret を複製。pull で 403 のときは robot を作り直す）
   kubectl --context prod -n latte create secret docker-registry latte-ai-registry \
     --docker-server=harbor.kigawa.net \
     --from-file=.dockerconfigjson=<(kubectl --context prod -n kaft-main get secret harbor-registry -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d)
   ```

2. 本体と認証プロキシを適用する。

   ```bash
   kubectl --context prod apply -f application/latte-ai/oauth2-proxy.yaml
   kubectl --context prod apply -f application/latte-ai/debug-html-rewrite.yaml
   kubectl --context prod apply -f application/latte-ai/service.yaml
   kubectl --context prod apply -f application/latte-ai/latte-ai.yaml
   kubectl --context prod -n latte rollout status deployment/latte-ai
   ```

3. Ingress を適用してから、**旧経路（host の引き継ぎ）**を行う。`latte-dev.kigawa.net` は ArgoCD 管理の旧 relay（`kigawa-net-latte-dev` 名前空間の `latte-dev-ing`）が同じ host を持つため、両立しない。新しい Ingress を適用したら旧 relay の Ingress を消す（relay の残りは別 PR でリポジトリから削除する）。

   ```bash
   kubectl --context prod apply -f application/latte-ai/ingress.yaml
   kubectl --context prod -n kigawa-net-latte-dev delete ingress latte-dev-ing
   ```

4. 確認する。起動行（`LLM: gemini`、`TTS: fish-audio`、`STT:` の行）と、外部からの到達（Cloudflare 経由。`docs/ingress-routing.md` の「確認の落とし穴」のとおり `--resolve` で測る。移行前は 503 だったのが、302（Keycloak）に変われば到達できている）。

   ```bash
   kubectl --context prod -n latte logs deploy/latte-ai --tail=20
   curl --resolve latte-dev.kigawa.net:443:<Cloudflare の IP> -s -o /dev/null -w '%{http_code}\n' https://latte-dev.kigawa.net/
   ```

戻し方: 移行前の `latte-dev.kigawa.net` は **503（旧 EndpointSlice が 2026-12-10 に死んだまま）**だったため、悪化の余地はない。すぐ戻すときは `kubectl --context prod -n latte delete ingress latte-ai` で host を手放し、`application/latte-dev/prod` を再適用すれば旧構成に戻る。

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

## リクエストの経路（#426 方針1 適用後）

Cloudflare → ionos HAProxy → prod クラスタの HAProxy Ingress → `latte` 名前空間の Service `latte-debug-auth`(oauth2-proxy)→ upstream。`/debug` は debug UI(`latte-ai:8766`、サイドカー nginx 経由)、それ以外の `/` は WS サーバー(`latte-ai:8765`、`proxyWebSockets: true`)へ流れる。旧 relay（`kigawa-net-latte-dev` 名前空間の EndpointSlice 経由）は 2026-12-10 の main クラスタ消滅とともに無効になり、削除する。

## 認証

`/debug` も WS(`/`)も、すべて oauth2-proxy の Keycloak 認証を通る。cookie は `--cookie-path=/` で両方に送られる。

- 未ログインのリクエストは、WS の upgrade も含めて 302(Keycloak へ)になる。
- 本体コンテナの `LATTE_AUTH_TOKEN`(Secret `latte-ai-auth`)は残す。未設定だと本体が `0.0.0.0` 待受を拒否して起動しないため。
- debug UI のトークン入力は、サイドカー `debug-html-rewrite`(nginx)が HTML を書き換えて不要にしている。latte-ai のコードは変えない。Service `latte-ai` の 8766 はサイドカー(8080)に向き、サイドカーが本体 `127.0.0.1:8766` へ中継しながら、`let WS_AUTH_TOKEN = "";` にトークンを入れ、`AUTH_TOKEN_REQUIRED` を `false` にする。UI はフォームを出さず、起動時に自動接続する。
- **トークンは配信される HTML に含まれる。** oauth2-proxy(Keycloak)の認証を通ったユーザーだけが取得できる。トークンは Secret から実行時に注入するので、Git には置かない。
- **non-browser クライアント(Unreal など)は Keycloak のセッション cookie を持たないため、接続できない。** 必要になったら、Bearer トークン対応(`--skip-jwt-bearer-tokens`)などを別途検討する。
