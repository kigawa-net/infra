# Mivra の本番を運用・調査するための API トークンを Terraform で発行する。
#
# 経緯: 調査のたびにダッシュボードでトークンを作るのをやめる。openbao-edge-token.tf
# と同じ cloudflare_account_token で発行し、値は opencode のシークレットストア
# (baton の cloudflare-api-token) に置く。
#
# 権限（アカウントスコープ）:
#   - D1 Read                 … send_jobs / delivery_events をクエリする
#   - Workers Scripts Read    … デプロイ済みスクリプトの設定・ binding を読む
#   - Workers Scripts Write   … 使わなくなった Worker secrets を削除する
#   - Account Analytics Read  … D1 の rowsRead を query ごとに集計して、
#                               フリー枠の読み取り上限(5M rows/日)を押し上げる
#                               クエリを特定する（2027-01-01 に実際に上限超過が発生）
# Write は secrets の削除のために足した（2027-01-01。SES 受信の撤去に伴う片付け）。
# D1 への書き込みや Worker の再デプロイはこのトークンでは行わないこと
# （デプロイは GitHub Actions の CLOUDFLARE_API_TOKEN が担う）。
#
# 使い方:
#   1. hardware/run.sh cloudflare apply -target=cloudflare_account_token.mivra_ops
#   2. output `mivra_ops_api_token` をシークレットストアに保存する
#      (value は作成時にしか API から返らない。控えは state と保存先)
#   ローテーション: terraform apply -replace='cloudflare_account_token.mivra_ops'

# 旧名 mivra_read から移動。moved によりトークンは作り直されず、値はそのまま。
moved {
  from = cloudflare_account_token.mivra_read
  to   = cloudflare_account_token.mivra_ops
}

data "cloudflare_account_api_token_permission_groups" "mivra_ops" {
  account_id = var.account_id
}

locals {
  mivra_ops_permission_group_names = toset([
    "D1 Read",
    "Workers Scripts Read",
    "Workers Scripts Write",
    "Account Analytics Read",
  ])

  # 同名グループがアカウント用とゾーン用で2件返ることがあるので、
  # このトークンが使うアカウントスコープ(com.cloudflare.api.account)側を選ぶ。
  mivra_ops_permission_group_ids = {
    for name in local.mivra_ops_permission_group_names :
    name => try(one(distinct([
      for g in data.cloudflare_account_api_token_permission_groups.mivra_ops.permission_groups :
      g.id if g.name == name && contains(g.scopes, "com.cloudflare.api.account")
    ])), null)
  }
}

resource "cloudflare_account_token" "mivra_ops" {
  account_id = var.account_id
  name       = "mivra-ops-terraform"

  policies = [{
    effect = "allow"
    permission_groups = [
      for name in local.mivra_ops_permission_group_names :
      { id = local.mivra_ops_permission_group_ids[name] }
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
      condition     = alltrue([for id in local.mivra_ops_permission_group_ids : id != null])
      error_message = "D1 Read / Workers Scripts Read / Workers Scripts Write / Account Analytics Read の権限グループが見つからない。プロバイダのトークンに Account: API Tokens = Read が無い可能性がある。"
    }
  }
}

output "mivra_ops_api_token" {
  description = "Mivra 運用・調査用トークン。value は作成時にしか返らないので保存先へ移す"
  sensitive   = true
  value       = cloudflare_account_token.mivra_ops.value
}
