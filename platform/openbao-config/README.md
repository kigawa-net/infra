# platform/openbao-config

OpenBao の **CI 認証**（`auth/jwt-github` と Role / Policy）を管理する Terraform root。
kigawa-net/infra#469 Phase 2、設計は [`docs/openbao-phase2-auth-design.md`](../../docs/openbao-phase2-auth-design.md) §2 / §3。

- Role は **repository + ref ごと**（例 `recl-main`）。`bound_claims` は
  `repository` と `ref` のみで固定し、`sub` の glob は使わない。
- Policy は読み取りだけ。読めるのは `kv/data/ci/<repo>/<ref>/*` と
  `kv/metadata/ci/<repo>/<ref>/*` だけ（既定 deny のため、ここに書かない経路は通らない）。
  `<repo>` は既定でリポジトリ名（`kigawa-net/recl` → `recl`）だが、**別 org に同名
  リポジトリがあってパスが衝突するとき**（例: `kigawa-net/infra` と `OneServerMC/infra`）
  は Role ごとに `kv_repo` で上書きできる（`oneservermc/infra` 等）。
- `token_ttl` 300 秒 / `token_max_ttl` 600 秒、`token_no_default_policy = true`。

## 適用は CI（WIF。設計 §5）

CI は GitHub OIDC の JWT で `terraform` Role に login し、短命 token を取る。
管理者 token は使わない。`bound_claims` は `kigawa-net/infra` + `refs/heads/main` に
固定しているので、fork や PR の ref では login 自体が失敗する。
`.github/workflows/openbao-config.yml` が main push と手動実行で plan / apply する
（`terraform-v2.yml` の検出はこのディレクトリを除外したまま）。
`terraform-validate.yml`（fmt / validate）は PR でも走る。

手順は workflow を見れば分かるが、要点は:

- OpenBao へは bao-02 の SSH forward（`127.0.0.1:18200 → 127.0.0.1:8200`）経由。
  Access を通らないので provider にヘッダ設定は要らない。
  `VAULT_TLS_SERVER_NAME=bao-02.kigawa.net` で証明書の名前検証を通す（実機確認済み）。
- `POST /v1/auth/jwt-github/login`（`role=terraform`）で取った token を `VAULT_TOKEN` に入れる。
  provider の block は空のまま（人間の `VAULT_TOKEN` 運用と共通）。

## 初回の Bootstrap（人間が1回だけやる）

backend 自体が無い間は login できないので、初回は管理者 token で人間が apply する。
2回目からは CI がやる。順番を守ると main が赤くならない:

```bash
# 1. この PR の branch にいること（マージするコードと同一であるため）
# 管理者の短命 token を入れる(画面に出さない)。OpenBao の OIDC で取得するか、
# break-glass なら docs/openbao-restore.md の generate-root 手順。
read -rs BAO_TOKEN; export BAO_TOKEN
export VAULT_ADDR=https://bao-02.kigawa.net:8200
export VAULT_TOKEN="$BAO_TOKEN"   # vault provider は VAULT_* を読む

./platform/run.sh openbao-config init
./platform/run.sh openbao-config plan    # backend + policy + role の追加だけであることを確認
./platform/run.sh openbao-config apply
unset BAO_TOKEN VAULT_TOKEN

# 2. マージする → .github/workflows/openbao-config.yml が No changes になる
```

初回は `hashicorp/vault` provider が OpenBao 2.7 で問題なく動くことを plan で確認する。
動かなければ `versions.tf` のバージョンを落として再確認する。

## CI 用シークレットの置き場所

```
kv/data/ci/<repo>/<ref>/<name>      # 例: kv/data/ci/recl/main/database-url
```

`<repo>` はリポジトリ名だけ（`kigawa-net/recl` → `recl`）、`<ref>` は
`refs/heads/main` → `main`。**書き込みは人間の管理者だけ**（CI 用の書込 Policy は作らない）。
同じリポジトリ名が別の org にあったら衝突する。そのときは Role に `kv_repo` を
設定してパスを分ける（例: OneServerMC/infra は `kv/data/ci/oneservermc/infra/main/*`）。

## Role を増やす

`variables.tf` の `ci_roles` に足すだけ:

```hcl
ci_roles = {
  infra-main = { repository = "kigawa-net/infra", ref = "refs/heads/main" }
  recl-main  = { repository = "kigawa-net/recl",  ref = "refs/heads/main" }
}
```

`refs/pull/*` 用の Role は作らない（設計 §2）。GitHub Environment を固定する場合は
`bound_claims` に `environment` を足す。

## 検証（CI と手元）

```bash
./scripts/validate-changed-terraform.sh   # fmt + validate(秘密不要)
./platform/run.sh openbao-config plan     # 人間だけ。実機の差分
```

ワークフロー側の self-test（自パスは読める / 他 repo は 403）は
`docs/openbao-phase2-rollout.md` の手順3 に書く。

## 今後の予定（未実装）

- 既存の `kv/` マウントと `auth/oidc-google` / `auth/oidc-ms` を import して管理下に置く
  （設計 §5）。現状はどちらも手動設定のまま。
- Cloudflare Access + Tunnel（設計 §1）は別モジュール。入口の経路であり、認可はここが担う。
