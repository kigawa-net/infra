# Mivra の本番を調査するための読み取り専用 API トークンを Terraform で発行する。
#
# 経緯: 調査のたびにダッシュボードでトークンを作るのは手間なので、
# openbao-edge-token.tf / r2_tokens.tf と同じ cloudflare_account_token で発行し、
# 値は opencode のシークレットストア( baton )に置く。
#
# 権限は読み取りだけ:
#   - D1 Read              … send_jobs / delivery_events をクエリする
#   - Workers Scripts Read … デプロイ済みスクリプトの設定を読む
# 書き込みはしない。トークンは調査用であり、本番の変更には使わないこと。
#
# 使い方:
#   1. hardware/run.sh cloudflare apply
#   2. output `mivra_read_api_token` をシークレットストアに保存する
#      (value は作成時にしか API から返らない。控えは state と保存先)
#   ローテーション: terraform apply -replace='cloudflare_account_token.mivra_read'

data "cloudflare_account_api_token_permission_groups" "mivra_read" {
  account_id = var.account_id
}

locals {
  mivra_read_permission_group_names = toset([
    "D1 Read",
    "Workers Scripts Read",
  ])

  # 同名グループがアカウント用とゾーン用で2件返ることがあるので、
  # このトークンが使うアカウントスコープ(com.cloudflare.api.account)側を選ぶ。
  mivra_read_permission_group_ids = {
    for name in local.mivra_read_permission_group_names :
    name => try(one(distinct([
      for g in data.cloudflare_account_api_token_permission_groups.mivra_read.permission_groups :
      g.id if g.name == name && contains(g.scopes, "com.cloudflare.api.account")
    ])), null)
  }
}

resource "cloudflare_account_token" "mivra_read" {
  account_id = var.account_id
  name       = "mivra-read-terraform"

  policies = [{
    effect = "allow"
    permission_groups = [
      for name in local.mivra_read_permission_group_names :
      { id = local.mivra_read_permission_group_ids[name] }
    ]
    # アカウントスコープの権限はリソースキーも com.cloudflare.api.account.<id>
    # (openbao-edge-token.tf と同様。edge.account にすると 1001 で拒否される)
    resources = jsonencode({
      "com.cloudflare.api.account.${var.account_id}" = "*"
    })
  }]

  # 無停止ローテーション: 先に新トークンを作ってから旧トークンを消す。
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = alltrue([for id in local.mivra_read_permission_group_ids : id != null])
      error_message = "D1 Read / Workers Scripts Read の権限グループが見つからない。プロバイダのトークンに Account: API Tokens = Read が無い可能性がある。"
    }
  }
}

output "mivra_read_api_token" {
  description = "Mivra 調査用の読み取り専用トークン。value は作成時にしか返らないので保存先へ移す"
  sensitive   = true
  value       = cloudflare_account_token.mivra_read.value
}
