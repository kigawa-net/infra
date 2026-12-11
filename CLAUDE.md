# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Conventions

- 日本語で話す。
- GitHub の操作（issue・PR の作成・閲覧・コメント・レビューなど）はすべて `gh` コマンドで行う。
- 作業フロー: issue 作成 → ブランチ作成 → 実装 → PR 作成（`Closes #N` を body に記載）→ レビュー → マージ。
  - ブランチ名は `<type>/<short-description>` 形式（例: `feat/add-node`, `fix/dns-config`）。
  - PR はタイトル・本文・レビューコメントを日本語で作成する。コマンド名、ファイルパス、識別子、固有名詞は原文のまま記載してよい。
  - PR は必ずレビューを経てからマージする。直接 `main` にコミットしない。
  - issueのクローズはPRマージ時に自動で行う（手動closeしない）。

## ネットワークの変更の注意(必読: docs/ingress-routing.md)

- 外部の経路は Cloudflare → ionos(haproxy、`mode tcp`、TLS 素通し)→ `10.0.0.240`(HAProxy Ingress)。**Host ベースの振り分けは、HAProxy Ingress が `Ingress` ごとに行う**。本番に Istio はない。ホストを足すときは `kigawa-net-k8s` に `Ingress`(`ingressClassName: haproxy`)を足すだけで、ionos の haproxy は触らない
- ionos の haproxy の `https_backend`、EasyTier の `secure_mode_enabled` と `proxy_network`、内部 DNS(Knot・kresd)、ufw・iptables は、**変更すると、全サイトが止まる**。変更の前に、現状と戻し方を記録し、変更のあとに、外部の経路で確認する(`curl --resolve <ホスト>:443:<Cloudflare の IP>`。普通の `curl` は、内部の経路で、障害に気づけない)
- 経路を変える変更は、1 台でカナリアして、悪化したら即ロールバックする

## Running Terraform

Each node is an independent Terraform root module. Use the shared `hardware/run.sh` — it fetches R2 credentials from Bitwarden and passes all arguments to `terraform`:

```bash
# Usage: ./hardware/run.sh <module> <terraform-args...>
# module: k8s1, k8s2, k8s4, k8s-worker3, k8s-worker5, ionos, cloudflare, bao-02, bao-03

# Initialize (first time or after provider changes)
./hardware/run.sh k8s1 init

# Plan / apply / destroy
./hardware/run.sh k8s1 plan
./hardware/run.sh k8s1 apply
./hardware/run.sh k8s1 destroy
```

`BWS_ACCESS_TOKEN` must be set in the environment before running any of these.

## Repository Structure

```
hardware/
  run.sh              # 共通wrapper: R2クレデンシャル取得 + terraform実行
  modules/
    k8s-control-plane/  # control-plane共通モジュール
    openbao-node/       # OpenBao ノード(raft voter)の構築。README 参照
  k8s1/               # control-plane node at 10.0.0.103 (クラスタ初期化ノード)
  k8s2/               # control-plane node at 10.0.0.120
  k8s4/               # control-plane node at 10.0.0.140
  k8s-worker5/        # worker node at 10.0.0.40
  bao-02/             # OpenBao raft voter(enabled=false の間は何もしない)
application/          # empty (future use)
platform/             # empty (future use)
```

Each subdirectory under `hardware/` is a self-contained Terraform root module with its own backend state key in Cloudflare R2 (`hardware/<last-octet>/terraform.tfstate`).

## Architecture

### Secrets

All secrets come from Bitwarden Secrets Manager via the `bws` CLI. Terraform accesses them through `data "external"` blocks that call `bws_get_value <uuid>` (a retry helper, see below). The R2 backend credentials are injected by `run.sh` (not in `.tf` files).

**`bws` は直接呼ばない。`lib/bws-retry.sh` の `bws_get_value` を使う。** Bitwarden の API は断続的に 503 を返す(2026-10-03、同期の約2.5%)。`value=$(bws secret get ... | jq -r .value)` は失敗しても空文字のまま進み、ionos の `wg0.conf` が `PublicKey =` 空で生成されてゲートウェイが停止した。`bws_get_value` は一時的なエラー(5xx/429/タイムアウト)だけを指数バックオフで再試行し、失敗・空・null なら `return 1` する。

```hcl
data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"   # hardware/<module>/ からの相対パス
    value=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}
```

- 必須のシークレットは `|| exit 1` で止める(任意なら `|| true`)。`export X=$(...)` は失敗が隠れるので、代入してから `export` する。
- テスト: `bash lib/test-bws-retry.sh`(偽の `bws` を使うので Bitwarden には接続しない)。
- OpenBao へ移行済みの 9 件は `lib/secret-get.sh` の `secret_get_value <uuid>` で読む(対応表 `scripts/bws-to-bao-map.tsv` の `migrate` 行、`scripts/secrets-to-migrate.csv`)。`SECRET_BACKEND` が `bws`(既定)なら従来通り bws、`bao-first` なら OpenBao 優先・失敗時 bws にフォールバック、`bao` なら OpenBao のみ。`keep` の 22 件は常に bws。CI の OpenBao ログインは `lib/bao-login-ci.sh`(`SECRET_BACKEND=bws` では何もしない)。

### Provisioning Pattern

Each module uses a single `null_resource` with SSH provisioners:

1. `data "external" "ssh_key"` — fetches the SSH private key from bws
2. `data "external" "sudo_password"` — fetches the sudo password from bws
3. `data "external" "join_info"` — SSHes to the existing control plane to generate a kubeadm join token (and certificate key for control-plane joins); for control-plane modules, also removes dead etcd members before generating the token
4. `provisioner "file"` — uploads a bash setup script to `/tmp/k8s-setup.sh`
5. `provisioner "file"` / `provisioner "remote-exec"` — 秘密は tmpfs に置いたファイルから標準入力で渡し、`sudo -S ... run -- bash /tmp/k8s-setup.sh < /dev/shm/<module>-secrets/sudo-pass` のように実行する(`lib/secret-stage.sh`)。コマンド文字列にパスワードを入れない

**sudo パスワードをコマンド文字列に入れない**(#441)。専用の tmpfs(`/dev/shm/<module>-secrets`)に `file` provisioner で 0600 の `sudo-pass` を置き、`sudo -S ... < .../sudo-pass` で標準入力から渡す。ディレクトリの作成・掃除は `lib/secret-stage.sh` の `prepare` / `run` / `clean` を使う。複数コマンドを実行するモジュールは `sudo -S -p '' "$@" < .../sudo-pass` の薄いラッパーを置く。`lib/test-sudo-password-quote.sh` と `.github/workflows/secret-hygiene.yml` が、`echo '<password>' | sudo -S` の再導入を検出する。

The setup script uses `trap cleanup EXIT` to roll back (purge packages, `kubeadm reset -f`, delete config files) if any step fails.

### Control-plane vs Worker join

- **Worker** (`hardware/`, `k8s-worker5/`): `data "external" "join_info"` SSHes to control plane and runs `sudo kubeadm token create --print-join-command`. Join uses `--token` and `--discovery-token-ca-cert-hash`.
- **k8s-worker5 の MAAS 用 shutdown 受け口**(kigawa-net/infra#416、既定は無効): `maas_shutdown_public_key` と `maas_shutdown_allowed_from` を指定すると、専用ユーザー `maas-shutdown`(公開鍵ログインのみ、forced command で `sudo -n shutdown -h now` だけ)を作る。join とは別の `null_resource.maas_shutdown`(`files/maas-shutdown-setup.sh`)。公開鍵を空に戻すと、ユーザーと sudoers を消す。Rack 側の仕様は `hardware/modules/maas-rack/README.md` の「SSH によるシャットダウン」。
- **Control-plane** (`k8s2/`): `join_info` は、ローカルのシェル変数の sudo パスワードを here-string(`<<<"$sudo_pass"`)で sudo に渡し(コマンド文字列には入れない)、2 つのコマンドを実行する: `kubeadm init phase upload-certs --upload-certs` (gets `certificate_key`) and `kubeadm token create --print-join-command`. Join additionally uses `--control-plane --certificate-key`.

### Heredoc quoting rules

Inside Terraform `<<-EOT` heredocs used for `data "external"` programs:
- `${var.foo}` is Terraform interpolation — expands at plan time
- `\$var` or `$(...)` is bash — escapes the Terraform interpolator

Inside `<<-SCRIPT` heredocs used for provisioner `file` content:
- `${var.foo}` still interpolates as Terraform
- Remote bash variables must use `\${var}` to avoid Terraform treating them as interpolations

The inner `bash -c '...'` commands that are passed to `sudo` use single quotes on the SSH command line, so dollar signs inside must be escaped as `\$` and inner double-quotes as `\"`.

### `run.sh` pattern

`hardware/run.sh` が唯一のエントリーポイント。モジュール名を第1引数に取る:

```bash
#!/usr/bin/env bash
set -ue
script_dir=$(cd "$(dirname "${BASH_SOURCE:-$0}")" && pwd)
module="${1:?Usage: $0 <module> <terraform-args...>}"
shift
export AWS_ACCESS_KEY_ID
export AWS_SECRET_ACCESS_KEY
source "$script_dir/../lib/bws-retry.sh"
AWS_ACCESS_KEY_ID=$(bws_get_value <uuid>)
AWS_SECRET_ACCESS_KEY=$(bws_get_value <uuid>)
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
terraform -chdir="$script_dir/$module" "$@"
```

### Adding a new node

1. Create `hardware/<node-name>/` with `main.tf`, `variables.tf`, `versions.tf`, `outputs.tf`
2. Set the backend `key` to `hardware/<last-octet>/terraform.tfstate`
3. Copy the appropriate `main.tf` template (worker or control-plane) and update `variables.tf` defaults for the new host IP
4. Run `./hardware/run.sh <node-name> init` then `apply`
