# R2 の S3 資格情報を Terraform で発行する

## 目的

これまで Cloudflare のダッシュボードで手作業で作っていた R2 の S3 互換キー
(Access Key ID / Secret Access Key) を、Terraform で発行・ローテーションできるようにする。

対象:

| 用途名 (`var.r2_tokens` の key) | バケット | 利用側 |
| --- | --- | --- |
| `terraform_state` | `infra` | 各モジュールの Terraform backend (`hardware/run.sh`, `platform/run.sh` が BWS から注入) |
| `etcd_backup` | `etcd-backup` | `hardware/modules/etcd-backup` (etcd スナップショット) |

## 仕組み

R2 の S3 資格情報は専用の鍵ではなく、**R2 権限を持つ Cloudflare API トークンそのもの**。

- Access Key ID = トークンの `id`
- Secret Access Key = `sha256(トークンの value)`

参照: <https://developers.cloudflare.com/r2/api/tokens/#get-s3-api-credentials-from-an-api-token>

`hardware/cloudflare/r2_tokens.tf` が **アカウント所有** のトークン
(`cloudflare_account_token`) をバケット単位 (`Workers R2 Storage Bucket Item Write`) で作り、
`output "r2_tokens"` で上記の変換をした S3 資格情報を出す。

ユーザー所有ではなくアカウント所有にしている理由: ユーザー所有だと、そのユーザーが
アカウントから外れた時点で Terraform の state が読めなくなるため。

## 前提

プロバイダのトークン (`var.api_token_bitwarden_id`) に **Account: API Tokens = Read / Edit** が要る。

- Read: `cloudflare_account_api_token_permission_groups` の取得 (無いと 403 で plan が失敗する)
- Edit: トークンの作成・削除

無い場合は Cloudflare ダッシュボードのトークン編集で権限を足す。プロバイダ自身のトークンは
自分では作れない (bootstrap) ので、この 1 点だけは手動のまま。

ローカルで apply するときは BWS のアクセストークンが必要
(`~/dev/bws` は失効している。`~/.bws_token` を使う):

```bash
export BWS_ACCESS_TOKEN="$(cat ~/.bws_token)"
```

## 適用

```bash
export BWS_ACCESS_TOKEN="$(cat ~/.bws_token)"
./hardware/run.sh cloudflare plan
./hardware/run.sh cloudflare apply
```

初回は 2 トークンの **add** だけ (DNS レコード等は変化しない)。

## 発行したキーの反映

Terraform の出力は sensitive なので、表示せずに利用側へ反映するスクリプトを使う。

```bash
# ~/.aws/credentials の [r2] を新しいキーに差し替える (state が読めることを確認、失敗時は元に戻す)
./scripts/r2-token-sync.sh terraform_state

# さらに BWS の backend 用 secret (hardware/run.sh / platform/run.sh が使う ID) も更新する
export BWS_ACCESS_TOKEN="$(cat ~/.bws_token)"
./scripts/r2-token-sync.sh terraform_state --bws

# etcd-backup 用 (hardware/k8s2 が読む BWS の secret も更新)
./scripts/r2-token-sync.sh etcd_backup --profile etcd-backup --bws
```

BWS の ID:

| 用途 | Access Key ID | Secret Access Key | 読み手 |
| --- | --- | --- | --- |
| `terraform_state` | `eb5eb0e8-2a4a-4398-a756-b37000d87d64` | `c39086cc-e112-40eb-b19f-b37000d89090` | `hardware/run.sh`, `platform/run.sh` |
| `etcd_backup` | `dcb5a742-001d-4b04-9581-b4dd00263c30` | `c4779430-503a-4cc0-b4fd-b4dd00263d66` | `hardware/k8s2` (`etcd_backup_r2_*`) |

`etcd_backup` は BWS の値を変えても、次の `hardware/k8s2` の apply までノードの
`/etc/etcd-backup/env` は旧キーのまま (両方有効な間は無停止)。apply で新キーが配られる。

## ローテーション

```bash
export BWS_ACCESS_TOKEN="$(cat ~/.bws_token)"
./hardware/run.sh cloudflare apply \
  -replace='cloudflare_account_token.r2["terraform_state"]'
./scripts/r2-token-sync.sh terraform_state --bws
```

`create_before_destroy` により、新トークンを作ってから旧トークンを消す。
反映 (`r2-token-sync.sh`) が終わるまで旧キーも有効なので、無停止で切り替えられる。

## 注意

- **`value` は作成時にしか API から返らない。** 再取得はできないので、Terraform state が唯一の控え。
  state はこのキー自身で読む R2 (`infra` バケット) にあるため、state を失うと再発行になる。
- `prevent_destroy` は付けていない (ローテーションを通常運用にするため)。
  `hardware/cloudflare` で `terraform destroy` を実行しないこと。
- state には Secret Access Key が入る。state バケットのアクセス権は現状のまま
  (backend 用キーを持つ者は全 state を読める) なので、新しい露出ではない。
- **Terraform 移行前 (2026-12-06 より前) にダッシュボードで作った R2 鍵 2 本が残っている。**
  いずれも全消費者の移行が済んで参照ゼロだが、**削除だけが未了**。API の `DELETE
  /accounts/<id>/tokens/<id>` は提供トークンの権限不足 (403 9109) で通らず、
  **Cloudflare ダッシュボード (R2 → Manage API Tokens) での手動削除が必要**。
  | 名前 | Access Key ID |
  |---|---|
  | `kinfra kaft` | `f187f7a87ac5ab2d425bfd783e11146f` |
  | `etcd-backup` | `f63bf7a368d630e94cac676f4ee8e05b` |
  削除後はこの表を消す。
