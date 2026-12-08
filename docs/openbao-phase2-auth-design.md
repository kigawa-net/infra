# OpenBao Phase 2: API 公開経路と CI 認証の設計

> **2026-12-06 更新。** (1) auto-unseal が 2026-11-27 から稼働しており、通常の再起動で
> Sealed のまま止まることはない（下の「先に直すべき点」の Unseal 鍵 3 名の記述は
> 鍵が無い・壊れている場合の話になった）。(2) 8200 は Forgejo PR #20 で
> **公開インターフェース用の listener を Terraform 管理下に置き、外部から UI に
> 到達できる状態**になった（`host-hardening` の `tcp_ports_on_public_interface` が
> ufw を許可）。§0 の「WireGuard 内のみ」を前提にした記述はこの範囲で古くなっている。
> 認証（JWT / Access）と KV 規約の設計自体は有効で、外部から UI が見えていても
> API は token なしでは読めない。

2026-12-02、issue #469。Phase 1（3 ノードの Raft）は稼働している。Phase 2 は、GitHub Actions などの外部クライアントから OpenBao を安全に使うための入口・認証・KV 規約・IaC を決める。**この文書は提案であり、実機は変更していない。**

## 0. 現状と、先に直すべき点

- 3 ノード構成: bao-01（K8s の StatefulSet）、bao-02 / bao-03（systemd）。OpenBao 2.7.2、Shamir 5/3、手動 Unseal。
- **再起動すると Sealed になり、Unseal 鍵保持者 3 名が必要**。listener の変更は、この作業窓を伴う。
- 2026-12-02 時点では、8200 がインターネットから直接届いていた。`openbao.hcl.tpl` の `${host}:8200` と、ノードの `ufw` の `8200/tcp on eth0` による。外部から `https://207.231.111.196:8200/v1/sys/health` が 429、`https://143.203.220.195:8200/v1/sys/health` が 200 を返すことを確認した。
  - **2026-12-02 に `ufw` の `8200/tcp on eth0` を両ノードから削除した**（OpenBao の再起動なし）。外部からは接続できず、WireGuard / Overlay / loopback からは従来どおり到達できることを確認した。8201 は元から `eth0` 許可が無く、外部から接続できない。
  - **public listener 自体は設定に残っている**（`${host}:8200`）。ただし module に `public_listener_enabled`（既定 true）を追加し、false の描画では listener が 2 つ（WireGuard / loopback）になることをテスト済み（PR #625）。削除の適用は OpenBao の再起動 → Unseal 鍵 3 名が必要なため、Phase 2 の作業窓で行う。それまでは `ufw` が防いでいる。
  - これは `docs/openbao-implementation-design.md` §2 の「8200 は WireGuard 上だけ。公開 IP に開けない」と、まだ完全には一致していない（listener が残るため）。

## 1. 決定: API の入口は A（Cloudflare Access + Tunnel）

| 案 | 判定 | 理由 |
|---|---|---|
| **A. Cloudflare Access + Tunnel** | **採用** | ノードの inbound を開けずに済む。Access が認証前の traffic を落とす。CI は Service Token + GitHub OIDC の 2 段。 |
| B. WireGuard 内の self-hosted runner | 不採用 | 公開リポジトリで fork PR を走らせる runner の分離コストが高い。 |
| C. Tunnel 直結（Access なし） | 不採用 | OpenBao の API をインターネットに晒す。認証前の rate limit / 遮断が無い。 |

- `bao.kigawa.net` を Access アプリケーションにする。ポリシーは (1) CI 用 Service Token、(2) 人間用 Google SSO。デフォルト deny。
- `cloudflared` を bao-02 / bao-03 の systemd で動かし、同じ tunnel に 2 connector で参加する。origin は `https://127.0.0.1:8200`、`originRequest.originServerName` は各ノードの FQDN（証明書の SAN と一致させる）。Cloudflare 側で health check を付け、Sealed / 停止したノードへ流さない。
- Access は**認可の境界ではない**。OpenBao の OIDC / JWT / Policy が最終判断をする。Access の SSO は「入口の絞り込み」と位置づける。
- 残る静的 secret は **Access の Service Token**（CI の GitHub Actions secrets に置く）。これは組織で 1 つ、ローテーション可能。OpenBao の JWT は別に必要なので、token 漏洩だけで KV は読めない。
  - 「CI に静的 secret を一切置かない」を必須にするなら C しかないが、公開 API のリスクを取らないため A とする。

## 2. GitHub Actions の JWT Auth

- `auth/jwt-github` を JWT backend としてマウントする。
  - `oidc_discovery_url = "https://token.actions.githubusercontent.com"`
  - `bound_audiences = ["bao.kigawa.net"]`
- Workflow 側: `permissions: id-token: write` を付け、`ACTIONS_ID_TOKEN_REQUEST_URL` に `audience=bao.kigawa.net` を付けて取得した JWT で login する。
- Role は **repository + ref ごと**に作る。例: `recl-main`。
  - `bound_claims = { repository = "kigawa-net/recl", ref = "refs/heads/main" }`
  - `token_no_default_policy = true`
  - `token_ttl = 300`、`token_max_ttl = 600`（秒）
  - `sub` の glob は使わない。`refs/pull/*` 用の Role は作らない。
  - GitHub Environment を使う場合は `environment` claim も固定する。
- 監査: login 失敗の急増、`auth/jwt-github` の token 発行数を監視する（§8 の監視項目に追加）。

## 3. KV v2 のパス規約

- マウントは既存の `kv/`（v2）。
- CI 用は `kv/data/ci/<repo>/<ref>/<name>` とする。`<ref>` は `main` などの短い名前（`refs/heads/` を除く）。
  - 例: `kv/data/ci/recl/main/database-url`
- Policy は Role ごとに 1 つ。読み取りだけ。
  - 許可: `kv/data/ci/<repo>/<ref>/*` の `read`、`kv/metadata/ci/<repo>/<ref>/*` の `read` / `list`
  - 禁止: 他の repo / ref、`kv/data/applications/*`、`sys/*`、`auth/*`
- runtime アプリ用の `kv/data/applications/<app>/<env>/*`（実装設計 §4）とは別の名前空間にし、CI がアプリ用の secret を読めないようにする。アプリに渡す場合は、アプリ専用の Role を別に作る。
- 書き込みは人間の管理者（OIDC）だけ。CI 用の書き込み Policy は作らない。

## 4. 人間の管理者認証と break-glass

`docs/openbao-implementation-design.md` §5 のとおり。Phase 2 で追加するのは Access の SSO 層だけで、認可は変えない。

- 管理者: `auth/oidc-google` / `auth/oidc-ms`。Keycloak は復旧経路に含めない。
- `userpass` は無効のまま。break-glass は Unseal 鍵保持者 3 名による `generate-root` のみ（`docs/openbao-restore.md`）。
- Access の Google SSO は入口の制限であり、OpenBao の OIDC login を省略しない。

## 5. IaC（`platform/openbao-config/`）

- vault provider の root module を新設し、次を管理する。
  - `auth/jwt-github` の backend と Role
  - `auth/oidc-google` / `auth/oidc-ms`（既存の手動設定を import してから管理下に置く）
  - `kv/` の mount（既存を import）
  - Policy（`policies/ci-<repo>.hcl`）と Role の対応
- state は R2 の `platform/openbao-config.tfstate`。backend の資格情報は既存の `run.sh` パターン。
- **適用は CI（WIF）**。`terraform` Role（`bound_claims` は `kigawa-net/infra` + `refs/heads/main`）
  に GitHub OIDC で login し、短命 token で `plan` / `apply` する。
  管理者 token は使わない。main への push（と手動実行）で `.github/workflows/openbao-config.yml` が走る。
  PR では login できないため `fmt` / `validate` のみ（従来どおり）。
  main に push できる権限があれば元から全 infra を触れる（SSH root・CF token）ので、
  この Role による権限拡大は無い。
- 初回（backend 自体が無い間）は login できないので、人間が管理者 token で1回だけ
  branch から apply する（`platform/openbao-config/README.md`「初回の Bootstrap」）。
  2回目（マージ後の CI）からは No changes になる。
- 初期の import 手順を `docs/openbao-phase2-rollout.md`（実装時に作成）に書く。

## 6. 脅威と障害時の挙動

| 事象 | 影響 | 対策 |
|---|---|---|
| Access / Tunnel 停止 | CI と外部 UI が止まる | 監視。復旧作業は WireGuard 経由で行う。 |
| Service Token 漏洩 | Access を通過される | それだけでは KV は読めない（GitHub OIDC の Role が必要）。即ローテーション。 |
| GitHub OIDC の設定ミス | 別 repo の Role に login できる | `bound_claims` を repository + ref で固定し、`sub` glob を使わない。CI で拒否テストを回す。 |
| OpenBao Sealed | CI は fail closed | 監視（最重要）。Unseal 手順は既存。 |
| 公開 listener の残存 | 認証前の攻撃面 | Phase 2 の作業窓で削除する（§0）。 |

## 7. 移行手順（実機は未実施）

1. 外部から 8200 を使っているもの（UI、OIDC の redirect、監視）を洗い出す。
2. `cloudflared` と Access アプリ、Service Token を用意する。**public listener はまだ残す**。
3. `jwt-github` を有効化し、`kigawa-net/infra` の self-test Role と canary を作る。workflow で「自パスは読める / 他 repo のパスは 403」を確認する。
4. 作業窓で public listener を無効化する。詳細は `docs/openbao-public-listener-removal.md` の手順に従う（`public_listener_enabled=false`、**bao-02 → bao-03（leader を最後）**、各 apply 後に鍵保持者 3 名で Unseal）。同じ再起動で `metrics_auth_field_enabled=false` も適用できる（OpenBao 2.7 の未対応 field の警告を消す）。`eth0` の 8200 許可は既に削除済み（ufw）。
5. 外部経路を Access 経由に切り替え、health check と CI の login を確認する。
6. recl の Role / パスを作り、recl #77 の CI を切り替える。GitHub Repository Secrets を削除する。
7. 手順と監視を文書化し、#469 の受け入れ条件を確認する。

## 8. 受け入れ条件との対応

- API 公開経路: 本書 §1 で A を決定。`docs/openbao-implementation-design.md` §10 の未決事項から参照する。
- `bound_audiences` / `bound_claims`: §2。
- KV パス: §3。recl #77 の `kv/data/ci/<repo>/<ref>/*` と一致させる。
- `platform/openbao-config/` の plan: 実装時に、管理者 token で差分が出ることを確認する。
- 他 repo / 他 branch が読めないこと: §7 の self-test workflow で確認する。
- 管理者 OIDC / break-glass: §4（既存設計を維持）。

## 9. 未決事項

- cloudflared をノードに置くか、K8s に置くか（復旧独立性と運用コスト）。
- public listener を削除する前に、外部 UI / OIDC の依存をどう移すか。
- Access の Service Token を GitHub secrets に置くことの許容（ゼロ静的 secret を優先するなら C を再検討）。
- CI の secret を `ci/` に置くか、`applications/` に寄せるか（アプリと CI の境界）。
