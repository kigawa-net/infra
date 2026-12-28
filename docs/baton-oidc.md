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

## Resource Indicators (RFC 8707) の扱い（2026-12-28 時点: 無効のまま）

MCP 2025-11-25 対応として Keycloak の experimental 機能 `resource-indicators` の
有効化を検討したが、次の理由で機能は無効のまま維持している。

- 機能は Keycloak 全体（全 realm）に効く。realm `kigawa-net` にも Claude / ChatGPT /
  Grok / Muse が recl 向けに `resource=https://recl.kigawa.net` または
  `https://recl.kigawa.net/mcp` を送っており、有効化すると以下が壊れる。
  - realm `kigawa-net` の CIMD profile に `cimd-resource-indicator-allow-list` が
    無いため、CIMD クライアントは `invalid_target` で拒否される。
  - DCR クライアント（Grok / Muse 等）は Audience mapper を持たないため、
    `ResourceIndicatorsPostProcessor` が `invalid_target` を返す。
  - post-processor はトークンの `aud` を `resource` の URL に**置換**するため、
    recl の `RECL_OIDC_AUDIENCE=recl` 検証（`recl:audience` スコープの aud=recl）と
    衝突する。
- realm `develop` でも DCR クライアントには CIMD executor のような自動 Audience
  mapper 付与が無く、事前の mapper 設定が要る。DCR はコネクタ追加ごとにクライアントが
  増えるため、realm デフォルトスコープで全クライアントの aud を汚さずに自動対応する
  手段が現状無い。
- 機能無効でも ChatGPT / Claude / Grok / Muse の認可・トークン取得・MCP 疎通は
  確認済み（Baton は `mcp_client_id` 未設定なら `azp` で通す）。realm `develop` の
  CIMD profile には `cimd-resource-indicator-allow-list: ["https://baton.kigawa.net/mcp"]`
  を設定済みで、有効化時に CIMD クライアントへ Audience mapper を自動付与できる。

将来有効化する場合のチェックリスト:

- [ ] recl（と必要なら admin-panel MCP など realm `kigawa-net` の resource server）が
      resource URL の `aud` を受け入れるよう実装・設定を更新する。
- [ ] realm `kigawa-net` の CIMD profile に `cimd-resource-indicator-allow-list` を設定する。
- [ ] 各 resource server クライアントに属性 `resource_url` を設定する（recl は URL が
      2 種類あるため要注意）。
- [ ] CIMD 以外の MCP クライアント（DCR / 静的）へ Audience mapper を配る仕組みを用意する。
- [ ] Baton で `mcp_client_id` を設定する場合は `https://baton.kigawa.net/mcp` を aud として
      許可するよう `oidc_verify_access_token` を更新する。
- [ ] k8s-system の Keycloak CR を `--features=cimd,resource-indicators` にして
      ローリング再起動し、全コネクタの認可・トークン取得を再確認する。
