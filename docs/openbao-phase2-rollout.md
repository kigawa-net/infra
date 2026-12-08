# OpenBao Phase 2 ロールアウト手順

2026-12-06、issue #469。設計は [`openbao-phase2-auth-design.md`](openbao-phase2-auth-design.md)、
実装の一部（`auth/jwt-github` と Role / Policy の IaC）は
[`../platform/openbao-config/`](../platform/openbao-config/) にある。本書は**実機に触れる順番と確認**を書く。

## 0. 現状（2026-12-06 実測）

| 項目 | 状態 |
|---|---|
| 8200 の公開 listener | **意図的に公開**（Forgejo PR #20）。`host-hardening` の `tcp_ports_on_public_interface` が ufw を許可、`openbao.hcl.tpl` が `${host}:8200` を描く |
| DNS | `bao-02.kigawa.net` / `bao-03.kigawa.net` に A 記録（**proxied なし**）。`bao.kigawa.net` は **CNAME → openbao Tunnel（proxied）**（2026-12-07、`hardware/dns/records.yaml`）。connector が無いうちは通らない。なお wildcard `*.kigawa.net` → `web-base` 経由で到達する k8s の Ingress `openbao`（`kigawa-net-k8s/openbao/ingress.yaml`、bao-01 の `ui = false`）も残っているが、CNAME が優先され使われない（CNAME を消せばこちらに戻れる）。**内部 DNS（Knot）にはこのレコードが無い**ので、社内からは `10.0.0.240`（wildcard の内部 A）に解決され、経路もクラスタ側のまま（`/ui/` は 404） |
| Cloudflare Access / Tunnel | **IaC 化済み**（`hardware/cloudflare/openbao-edge.tf`、2026-12-07 apply 済み）。トンネル1本・Service Token1本・Access アプリ1件（既定 deny + CI 用ポリシー）。人間用 Google SSO ポリシーは IdP 次第で別 PR。Sealed 対策は各 connector の sealed-guard（`hardware/modules/cloudflared`、30秒ごとに health を見て起こす/止める） |
| Cloudflare API トークン（入口用） | `hardware/cloudflare/openbao-edge-token.tf` の `cloudflare_account_token.openbao_edge` で**自動発行**。Tunnel / Zero Trust / Access の Read+Write のみを持つ専用トークンで、値は BWS（`scripts/openbao-edge-token-sync.sh`）に保存、ID は `var.openbao_edge_api_token_bitwarden_id`。既存トークン（DNS / zone / R2）は権限変更なし |
| OpenBao の管理者 | root token は初期設定後に失効済み（設計どおり）。管理者は `auth/oidc-google` 経由 = **人間がログインして短命 token を取る**。break-glass は Unseal 鍵保持者3名の `generate-root` |
| CI 認証の IaC | `platform/openbao-config/`（jwt-github + Role + Policy）。**適用は未実施**（上記の管理者 token が要る） |
| 作業端末の bws | **`~/.bws_token` が有効**（2026-12-07 確認、`bws secret list` 217件）。`~/.profile` の `BWS_ACCESS_TOKEN` は `invalid_client`（無効）なので、同じ変数に上書きしないこと。CLI は `/tmp/opencode/bws/bws`（2.1.0、checksum 検証済み） |

## 1. 入口を作る（Cloudflare 側。OpenBao の管理者 token は不要）

**2026-12-07 以降は 1〜3 と 5 が IaC にある**（専用トークンは
`openbao-edge-token.tf` が発行、BWS 同期は `scripts/openbao-edge-token-sync.sh`、
Sealed 対策は `hardware/modules/cloudflared` の sealed-guard）。
以下は「CI の apply で何が起きるか」の説明。

1. **Service Token を発行**（IaC: `cloudflare_zero_trust_access_service_token.openbao_ci`）。値は
   `terraform output -raw openbao_access_service_token` から、**`CF_ACCESS_CLIENT_ID` /
   `CF_ACCESS_CLIENT_SECRET`** として置く（2026-12-07 設置済み）:
   GitHub の Repository Secrets（`kigawa-net/infra`）と、Forgejo の **Organization Secrets**
   （`kigawa-net`。主要 CI はこちら）の両方。組織共通・ローテーション可能（設計 §1）。
   ローテ時は `terraform apply -replace='cloudflare_zero_trust_access_service_token.openbao_ci[0]'`
   で作り直し、**両方の secret を上書きしてから**旧値を使う workflow を止める。
2. **Access アプリを `bao.kigawa.net` で作成**（IaC）。ポリシーは (a) CI 用 Service Token（IaC 済み）、
   (b) 人間用 Google SSO。既定 deny。Google IdP が未設定なら (b) は後回しにできる
   （(a) だけでも CI は動く。人間の UI は一旦直 IP のまま）。
3. **Tunnel を1本作り、connector を bao-02 / bao-03 の2台に置く**（トンネル本体は IaC 済み）。
   - credentials は `terraform output -raw openbao_tunnel` → `hardware/bao-0X` が
     `terraform_remote_state` で読む。**git にも BWS にも置かない**（state が唯一の控え）。
   - origin: `https://127.0.0.1:8200`、`originRequest.originServerName` は各ノードの FQDN
     （証明書の SAN と一致させる。`bao-02.kigawa.net` / `bao-03.kigawa.net`）
   - `cloudflared` は systemd で。`hardware/modules/cloudflared` を使う。
     **1台ずつ**適用して疎通を確認してから次へ（OpenBao と同じカナリア順）。
     有効化は `cloudflared_enabled = true`（既定 false）。
4. DNS に `CNAME bao.kigawa.net → <tunnel-id>.cfargotunnel.com`（proxied）を足す。
   **1 台目の connector（bao-02）が tunnel に繋がったことを確認してから**足す
   （先に足すと connector が無いうちに外部経路だけ切り替わる）。
   足すまで既存の経路（wildcard → web-base / 直 IP / `bao-02.kigawa.net`）は一切変わらない。
   2 台目（bao-03）はこの後でもよい。
5. Sealed / 停止したノードへ流さない（IaC: `hardware/modules/cloudflared` の
   sealed-guard。2026-12-07 追加）。Cloudflare 側に origin の health check が無い
   ため（Tunnel は繋がっている connection に振るだけ）、各ノードで
   `cloudflared-sealed-guard.sh` が 30 秒ごとに裏の `/v1/sys/health` を見て、
   `200`(active) / `429`(standby) のときだけ connector を起こす。
   `503`(sealed) / `501` / 接続不可なら止め、Tunnel の connection を消して
   残りの connector にだけ流す。認証は使わない（health は未認証で返る）。
   auto-unseal で復旧すれば起こすので通常は人の手が要らない。
   監視は `openbao-exposure-check.yml` の「Tunnel 経路の検査」（下の確認を CI が毎時実施）。

**確認**: `curl --resolve bao.kigawa.net:443:<Cloudflare IP> https://bao.kigawa.net/ui/` が
Service Token なしでは 403（Access が拒否）、付けると 200。
runner の DNS は内部(Knot)を引くことがあるため、CI では公開 DNS(DoH)で edge の IP を
取って `--resolve` で外部経路を強制する。詳細な疎通は `docs/ingress-routing.md` の「外部の経路」に従う。

## 2. JWT 認証を入れる（`platform/openbao-config`）

人間が管理者 token で適用する（README「適用は人間だけ」参照）。

```bash
read -rs BAO_TOKEN; export BAO_TOKEN
export VAULT_ADDR=https://bao-02.kigawa.net:8200
export VAULT_TOKEN="$BAO_TOKEN"
./platform/run.sh openbao-config init
./platform/run.sh openbao-config plan    # jwt-github backend / policy / role の追加だけであることを確認
./platform/run.sh openbao-config apply
unset BAO_TOKEN VAULT_TOKEN
```

初回は `hashicorp/vault` provider が OpenBao 2.7 で動くかを plan で確かめる（§0 の注意）。

### self-test（設計 §7 3.）

`kigawa-net/infra` の canary Role（`infra-main`）だけ入れてある。ワークフローで次を確認する:

1. `permissions: id-token: write` 付きの workflow で
   `ACTIONS_ID_TOKEN_REQUEST_URL` + `audience=bao.kigawa.net` から JWT を取り、
   `POST /v1/auth/jwt-github/login` で login する → 200 で自己の policy が付く。
2. `kv/data/ci/infra/main/*` を読める（値は人間が置いた canary）。
3. **拒否テスト**: 他 repo（`kv/data/ci/recl/main/x`）を読もうとして 403、
   `sys/*` も 403。ここで弾けなければ `bound_claims` の設定を疑う。

> **注意（2026-12-07 実測）**: CI から `bao.kigawa.net` を叩く全ての `bao` CLI 呼び出し
> （login も KV 読みも）には Access の Service Token ヘッダが要る。付けないと
> OpenBao の前に Access が 403 で落とす。`bao` CLI 2.7.2 は `VAULT_HEADERS`
> 環境変数を**読まない**（ダミーサーバで header が出ないことを確認）。
> `-header 'CF-Access-Client-Id=...' -header 'CF-Access-Client-Secret=...'` なら
> 全要求に付く（`bao status` で tunnel 経由の実機確認済み）。
> `CF_ACCESS_CLIENT_ID` / `CF_ACCESS_CLIENT_SECRET` は GitHub repo secrets と
> Forgejo org secrets の両方に設置済み（§1）。T6 の `lib/bao-login-ci.sh` 側で対応する。

## 3. シークレットを置く（人間）

`kv/data/ci/<repo>/<ref>/<name>` に書く。書き込みは管理者だけ（CI の書込 Policy は作らない）。
まず canary（ダミー値）を `kv/data/ci/infra/main/` に置く。

## 4. CI を切り替える（recl #77 から順に）

1. 対象リポジトリの `ci_roles` に Role を足して apply（`platform/openbao-config/README.md`）。
2. workflow を `id-token: write` + JWT login に書き換える。
3. 動作確認後、GitHub Repository Secrets から旧シークレットを**削除**する（削除が最後）。

## 5. 監視と受け入れ条件

- `auth/jwt-github` の login 失敗の急増、token 発行数（設計 §2）。
- OpenBao の Sealed（最重要、既存の sealed alert が担当）。sealed-guard が
  connector を止めるので、Sealed 中は Tunnel 経由の health が 200 でなくなる。
- Access / Tunnel の停止（外部経路が止まる。復旧は WireGuard 経由）。
  `openbao-exposure-check.yml` の「Tunnel 経路の検査」が毎時（と main push で）見る:
  token なし 403（Access の deny）+ Service Token 付き 200・Sealed なし。
  runner の DNS が内部を引いても DoH + `--resolve` で外部経路を強制する。
- 受け入れ条件は設計 §8 の対応表をそのまま使う。

## ロールバック

- **JWT 認証**: `vault_jwt_auth_backend_role` / `vault_policy` を消してから
  `vault_jwt_auth_backend` を消す（backend を先に消すと role が残って apply が失敗する）。
  既存の CI はまだ GitHub Secrets 経由なので、切り替える前なら影響なし。
- **入口**: DNS の CNAME を消せば直 IP の経路に戻る。Tunnel / Access アプリは残しておいてよい。
- **public listener**: 現状は意図的に公開。閉じる場合は
  [`openbao-public-listener-removal.md`](openbao-public-listener-removal.md)（現状は適用しない旨を冒頭に書いた）。
