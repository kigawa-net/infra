# baton.kigawa.net を oauth2-proxy から Baton 自身の OIDC ログインへ移行する

Baton v0.10.237 以降は、oauth2-proxy を挟まずに Keycloak の OIDC でログインできる。
このメモは IaC（このリポジトリ）と main ホストの設定、切り替え手順をまとめる。

**2026-12-15 移行完了**: 下の IaC と main ホスト設定を適用し、k8s の baton oauth2-proxy を
socat の透過プロキシ（kigawa-net-k8s `opencode/baton-proxy-*.yaml`）に置き換えた。
`https://baton.kigawa.net/` → Baton の `/auth/login` → Keycloak（`/auth/callback`）で動作確認済み。

## 構成

```
ブラウザ → Cloudflare → ionos(HAProxy) → HAProxy Ingress → main ホストの Baton(8788)
                                                             ├ /auth/login → Keycloak
                                                             └ /auth/callback ← Keycloak
```

- 移行前: HAProxy Ingress → k8s の oauth2-proxy → main の Baton
- 移行後: HAProxy Ingress → main の Baton（Baton が Keycloak と直接やり取り）

## IaC（platform/opencode）

- Keycloak クライアント `baton` は PUBLIC + PKCE のまま。`valid_redirect_uris` に
  `${baton_origin}/auth/callback` を追加する。移行が終わるまで `/oauth2/callback` も残す
- Baton 自身のログインでは `client_secret` を使わないため、セッションクッキーの署名鍵
  `cookie_secret` が必要。`random_password` で生成し、BWS の
  `baton-oidc-cookie-secret` に保存する
- 出力 `baton_oidc_cookie_secret_bws_id` で BWS のシークレット ID を確認できる

```bash
./platform/run.sh opencode plan
./platform/run.sh opencode apply
```

## main ホストの設定

Baton は起動中なら、リポジトリの `baton` が実行中より新しくなった時点で
1 分以内に `~/.local/bin/baton` へ配置して再起動する（v0.10.258 以降）。
初回のセットアップだけ `install.sh` を実行する。

```bash
cd ~/dev/kigawa-net/baton
./install.sh
```

2. BWS から cookie_secret を取得し、`~/.config/baton/baton.json` に追記する:

```bash
bws secret get "$(cd ~/dev/kigawa-net/infra && ./platform/run.sh opencode output -raw baton_oidc_cookie_secret_bws_id)" --output json | jq -r .value
```

```json
{
  "oidc": {
    "issuer": "https://user.kigawa.net/realms/develop",
    "client_id": "baton",
    "cookie_secret": "（上の値）",
    "redirect_url": "https://baton.kigawa.net/auth/callback",
    "allowed_emails": ["account@kigawa.net"],
    "secure_cookie": true
  }
}
```

3. 再起動する:

```bash
systemctl --user restart baton
journalctl --user -u baton -n 50
```

## 切り替え

1. k8s 側の `baton.kigawa.net` の経路から oauth2-proxy を外し、main ホストの 8788 へ
   直接向ける（HAProxy Ingress の Ingress を変更する。経路の注意は
   `docs/ingress-routing.md` を参照）
2. 外部の経路で確認する（Cloudflare を通る `curl`）:

```bash
curl --resolve baton.kigawa.net:443:<Cloudflare の IP> -I https://baton.kigawa.net/
# 302 /auth/login → Keycloak のログイン画面へ
```

3. ブラウザでログインし、`/auth/status` が `{"oidc":true,"loggedIn":true,...}` を返すこと、
   会話の送信・停止ができることを確認する
4. 問題なければ Keycloak クライアントから `/oauth2/callback` を外し、
   oauth2-proxy のリソースを kigawa-net-k8s から削除する

## ロールバック

- `baton.json` から `oidc` を削除（または `null`）して `systemctl --user restart baton`
- Ingress を oauth2-proxy 経由に戻す
- Keycloak クライアントの `/auth/callback` は残しても害はない

## 注意

- パブリッククライアント + PKCE なので `client_secret` は不要。`cookie_secret` を
  失うと既存セッションは無効になる（再ログインすればよい）
- `allowed_emails` / `allowed_domains` が空だと、realm で認証できた全員が Baton に入れる。
  現在の運用に合わせて `account@kigawa.net` を明示する
- Baton のログアウトは Keycloak の `end_session_endpoint` も叩く。Baton のクッキーだけ
  消したい場合は `/auth/logout?local=1`

## リモートMCP の OAuth（v0.10.415）

`https://baton.kigawa.net/mcp`（リモート MCP エンドポイント）は、静的トークンの代わりに
Keycloak の OAuth 認可コードフロー（PKCE）で認証できる。

- クライアント `baton-mcp`（PUBLIC + PKCE、コールバックはクライアント側の
  `http://127.0.0.1:19516/callback`）。OpenCode なら `/mcps` からサインインする
- アクセストークン（JWT）は Baton が realm の JWKS で署名検証し、`allowed_emails`
  （`account@kigawa.net`）をブラウザログインと同じ基準で効かせる
- Keycloak のアクセストークンは aud に自分の client を含まないことが多いため、
  audience mapper で `baton` を aud に含める（`keycloak_openid_audience_protocol_mapper`）。
  これで Baton 側の audience 検証が baton.json の変更なしで通る
- さらに絞りたいときは baton.json の `oidc.mcp_client_id: "baton-mcp"` を設定する
  （発行クライアントを azp / aud で確認する。省略時は `oidc.client_id` のトークンだけ通す）

```bash
./platform/run.sh opencode plan
./platform/run.sh opencode apply
```

OpenCode 側の設定例（グローバル opencode.json の `mcp.servers.baton`）:

```json
{
  "type": "remote",
  "url": "https://baton.kigawa.net/mcp",
  "oauth": {
    "client_id": "baton-mcp",
    "scope": "openid email profile",
    "callback_port": 19516,
    "redirect_uri": "http://127.0.0.1:19516/callback",
    "auth_server_metadata_url": "https://user.kigawa.net/realms/develop/.well-known/openid-configuration"
  }
}
```

### Claude など DCR を使うクライアント向けの Trusted Hosts（スクリプト）

Claude のカスタムコネクタは**動的クライアント登録（DCR）**でクライアントを作る。
realm `develop` の匿名登録は既定の「Trusted Hosts」ポリシーがすべて拒否するため、
`platform/opencode/dcr-trusted-hosts.sh`（`user.kigawa.net` / `claude.ai` / `localhost` /
`127.0.0.1` / `*.kigawa.net` を許可）で設定する。
Keycloak provider v4 には client-registration-policy のリソースが無く、provider 5.x への
引き上げは既存 state への影響が読めないため、Admin REST を直接叩くスクリプトにした。
GET で現在の匿名ポリシーを取り、trusted-hosts の config だけ置き換えて PUT する
（他の匿名ポリシーは壊さない。冪等で再実行可）。

拒否されているときの Keycloak 側のエラーは
`Policy 'Trusted Hosts' rejected request to client-registration service. Details: Host not trusted.`
（403）。Claude 側には「アプリ設定の一部が受け付けられませんでした」という
generic な拒否としてしか見えない。

実行（BWS_ACCESS_TOKEN は run.sh と同じ環境）:

```bash
cd ~/dev/kigawa-net/infra
export BWS_ACCESS_TOKEN=...
./platform/opencode/dcr-trusted-hosts.sh
```

DCR で作られたクライアントに audience mapper は付かないため、Baton は
v0.10.417 以降、`oidc.mcp_client_id` が無ければ realm 内クライアントの
トークンを通す（issuer の署名検証と email 許可リストは常に有効）。

## Resource Indicators (RFC 8707) の扱い（2026-12-29 有効化済み）

2026-12-29 に Keycloak の experimental 機能 `resource-indicators` を有効化した
（k8s-system の Keycloak CR `keycloak/keycloak.yml`: `features: cimd,resource-indicators`）。
`resource` パラメータ付きの認可リクエストでは access token の `aud` がリソース URL に
置換され、未許可の URL は `invalid_target` で拒否される。

### 設定

- realm `develop`（baton）:
  - クライアントスコープ `baton:audience`（`included.custom.audience=https://baton.kigawa.net/mcp`）
    を realm デフォルトと既存 MCP クライアント（CIMD URL 形 / DCR UUID 形 / `baton-mcp`）に付与。
    `keycloak/baton-mcp-setup.yaml` の CronJob が毎時冪等保証する。
  - `baton` クライアント属性 `resource_url=https://baton.kigawa.net/mcp`。
  - CIMD profile の `cimd-resource-indicator-allow-list`: `["https://baton.kigawa.net/mcp"]`。
- realm `kigawa-net`（recl / admin-panel MCP / kivra MCP）:
  - realm デフォルトスコープ `recl:audience` に `https://recl.kigawa.net` と
    `https://recl.kigawa.net/mcp` の Audience mapper を追加（非 resource トークンの aud=recl は維持）。
  - `recl` クライアント属性 `resource_url=https://recl.kigawa.net`。
  - CIMD profile の allow-list: `https://recl.kigawa.net` / `https://recl.kigawa.net/mcp` /
    `https://admin.kigawa.net/mcp` / `https://kivra-dev.kigawa.net/mcp`。
  - recl は `RECL_OIDC_AUDIENCE` をカンマ区切り複数対応にした（recl `8951e9f`、
    kigawa-net-k8s `2cc7636e`）。設定値は
    `recl,https://recl.kigawa.net,https://recl.kigawa.net/mcp`。
- CIMD クライアント（Claude / ChatGPT）は CIMD executor が認可リクエスト時に
  `cimd-resource-indicator-*` Audience mapper を自動付与する。DCR クライアント
  （Grok / Muse）は `baton:audience`（develop）と `recl:audience`（kigawa-net）で対応する。

### 確認結果（2026-12-29）

- Keycloak 2/2 ローリング更新後も OIDC discovery は 200。
- develop / kigawa-net の CIMD・DCR クライアント（Claude / ChatGPT / Grok / Muse）で
  `resource` 付き認可リクエストが 200。
- 一時クライアントの client_credentials で `resource=https://baton.kigawa.net/mcp` →
  `aud="https://baton.kigawa.net/mcp"`、未許可 resource → 400 `invalid_target`。
- kigawa-net の URL aud トークンで recl `/mcp` initialize が 200（複数 aud 対応の実機確認）。
- baton v0.10.584 以降は Bearer トークンの `aud` に `https://baton.kigawa.net/mcp`
  （`oidc.mcp_audience` 未設定時は `oidc.redirect_url` の origin + `/mcp`）を要求する。
- baton `/mcp` は未認証 401 + `WWW-Authenticate`（正常）。

### ロールバック

k8s-system の Keycloak CR を `features: cimd` に戻してローリング再起動する。
Audience mapper / allow-list / recl の複数 aud 対応は機能無効時も無害なので残してよい。
