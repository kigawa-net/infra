# latte-ai の `/debug` 認証

## main クラスタへの反映順序

`/debug` 認証のマニフェストは ArgoCD 管理外のため、main クラスタを対象に手動で `kubectl apply` する。以下のコマンドはリポジトリのルートで実行する。

1. `latte` 名前空間に Secret `latte-debug-auth-secret` を `kubectl` で手動作成する。main クラスタには `BitwardenSecret` の CRD がない。

   ```bash
   c=$(bws secret get fa1bda94-641d-42c1-81c5-b50c00a23e48 --output json | jq -r .value)
   p=$(bws secret get 79384203-c51c-47fd-a188-b50c00a23e45 --output json | jq -r .value)
   kubectl -n latte create secret generic latte-debug-auth-secret --from-literal=cookie-secret="$c" --from-literal=proxy-secret="$p"
   ```

   BWS ID は `platform/latte-debug-proxy` の Terraform 出力を参照する。`cookie-secret` は `cookie_secret_bws_id`、`proxy-secret` は `proxy_secret_bws_id` に対応する。

2. `kubectl apply -f application/latte-ai/oauth2-proxy.yaml` を実行する。`kubectl -n latte rollout status deployment/latte-debug-auth` で起動を確認する。
3. `kubectl apply -f application/latte-ai/ingress.yaml` を実行する。先に Ingress を反映すると、認証プロキシが応答できるようになるまで `/debug` が HTTP 503 を返す。

## clientSecret について

Keycloak の `latte-debug-proxy` は PUBLIC クライアントで、PKCE（S256）を使用するため、クライアントシークレットは検証されない。
oauth2-proxy は `clientSecret` が空だと起動しないため、`alpha.yaml` にはダミー値を設定する。

## 許可ユーザー

`oauth2-proxy.yaml` の ConfigMap `latte-debug-auth-config` の `data.emails.txt` に、Keycloak の `kigawa-net` レルムのユーザーの `email` を 1 行に 1 件ずつ記載する。

## リクエストの経路

Cloudflare → ionos HAProxy → prod クラスタの HAProxy Ingress（`kigawa-net-latte-dev` 名前空間）→ Service `latte-dev-svc` → EndpointSlice `192.168.1.242:80` → main クラスタの nginx Ingress（`latte` 名前空間）→ Service（`/debug` は `latte-debug-auth`、`/` は `latte-ai`）。
