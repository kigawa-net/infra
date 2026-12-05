# R2 の S3 互換資格情報 (Access Key ID / Secret Access Key) を Terraform で発行する。
#
# 仕組み (Cloudflare の仕様):
#   - R2 の S3 資格情報は「専用の鍵」ではなく、R2 権限を持つ Cloudflare API トークンそのもの。
#     Access Key ID = トークンの id
#     Secret Access Key = sha256(トークンの value)
#   参照: https://developers.cloudflare.com/r2/api/tokens/#get-s3-api-credentials-from-an-api-token
#
# これにより、これまでダッシュボードで手作業で作っていた
# 「Terraform backend 用」「etcd-backup 用」の R2 キーを IaC で発行・ローテーションできる。
#
# アカウント所有トークン (cloudflare_account_token) を使う:
#   ユーザー所有だと、そのユーザーがアカウントから外れた時点で Terraform の state が読めなくなる。
#   アカウント所有ならアカウントに紐づくので、長期の資格情報として安全。
#
# 前提:
#   - var.api_token_bitwarden_id のトークンに Account: API Tokens = Read / Edit が要る。
#     Read: cloudflare_account_api_token_permission_groups の取得 (無いと 403 で plan が失敗)
#     Edit: トークンの作成・削除
#   - value は作成時にしか API から返らない。再取得はできないので state が唯一の控えになる
#     (state はこの資格情報自身で読む R2 の infra バケットにある)。state を失うと再発行になる。
#
# ローテーション:
#   terraform apply -replace='cloudflare_account_token.r2["terraform_state"]'
#   → create_before_destroy で新トークンを作ってから旧トークンを消す。
#   → 出力を scripts/r2-token-sync.sh で ~/.aws/credentials と BWS に反映する。
#   prevent_destroy は付けない (ローテーションを通常運用にしたいため)。誤削除が怖い場合は
#   hardware/cloudflare で terraform destroy を使わないこと。

data "cloudflare_account_api_token_permission_groups" "r2" {
  account_id = var.account_id
}

locals {
  # バケット内のオブジェクトを読み書き・列挙できる権限。バケット単位で resources を絞る。
  r2_bucket_item_write_permission_group_id = one([
    for g in data.cloudflare_account_api_token_permission_groups.r2.permission_groups :
    g.id if g.name == "Workers R2 Storage Bucket Item Write"
  ])
}

resource "cloudflare_account_token" "r2" {
  for_each = var.r2_tokens

  account_id = var.account_id
  name       = "r2-${each.key}-terraform"

  policies = [{
    effect            = "allow"
    permission_groups = [{ id = local.r2_bucket_item_write_permission_group_id }]
    resources = jsonencode({
      "com.cloudflare.edge.r2.bucket.${var.account_id}_default_${each.value.bucket}" = "*"
    })
  }]

  # ローテーション時に新トークンを作ってから旧トークンを消す (無停止)。
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = local.r2_bucket_item_write_permission_group_id != null
      error_message = "権限グループ 'Workers R2 Storage Bucket Item Write' が見つからない。プロバイダのトークンに Account: API Tokens = Read が無い可能性がある。"
    }
  }
}

output "r2_tokens" {
  description = "用途名 => S3 資格情報。scripts/r2-token-sync.sh が ~/.aws/credentials / BWS へ反映する"
  sensitive   = true
  value = {
    for key, token in cloudflare_account_token.r2 : key => {
      access_key_id     = token.id
      secret_access_key = sha256(token.value)
      bucket            = var.r2_tokens[key].bucket
      endpoint          = "https://${var.account_id}.r2.cloudflarestorage.com"
    }
  }
}
