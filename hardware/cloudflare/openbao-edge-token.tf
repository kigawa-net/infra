# OpenBao の入口(Tunnel / Access)を管理する専用 API トークンを Terraform で発行する
# (#469 Phase 2「token 作成の自動化」)。
#
# 経緯(2026-12-07 実測): 既存のトークン(var.api_token_bitwarden_id)には Zero Trust の
# 権限が無く、`POST /cfd_tunnel` と `POST /access/service_tokens` が 403 だった。
# ダッシュボードで権限を足すのではなく、**トークンそのものを IaC で作り直す**方針にした
# (hardware/cloudflare/r2_tokens.tf と同じ cloudflare_account_token。
#  作成には Account: API Tokens = Write が要るが、これは既に使っている)。
#
# 使い方:
#   1. apply → トークンが作られ、output `openbao_edge_api_token` に出る
#      (value は作成時にしか API から返らない。控えは state と、次の手順の BWS)
#   2. `./scripts/openbao-edge-token-sync.sh` で BWS に保存し、出た ID を
#      `var.openbao_edge_api_token_bitwarden_id` の既定値に書く
#   3. ID が入ると `provider "cloudflare" { alias = "openbao_edge" }` が動き、
#      Tunnel / Access のリソースをこのトークンで管理する(それまでは数を0にして飛ばす)
#
# 既存のトークンはそのまま。DNS と zone 設定はこちらが触る。

data "cloudflare_account_api_token_permission_groups" "openbao_edge" {
  account_id = var.account_id
}

locals {
  # Tunnel / Access の Read と Write。plan が refresh で既存リソースを読むので Read も要る。
  openbao_edge_permission_group_names = toset([
    "Cloudflare Tunnel Read",
    "Cloudflare Tunnel Write",
    "Zero Trust Read",
    "Zero Trust Write",
    "Access: Apps and Policies Read",
    "Access: Apps and Policies Write",
    "Access: Service Tokens Read",
    "Access: Service Tokens Write",
    "Access: Policies Read",
    "Access: Policies Write",
  ])

  # 同名のグループが2件返る(スコープ違い: アカウント用とゾーン用)。
  # このトークンはアカウントスコープ(com.cloudflare.edge.account.*)で使うので、
  # アカウント側の id を選ぶ。無ければ null にして precondition で止める。
  openbao_edge_permission_group_ids = {
    for name in local.openbao_edge_permission_group_names :
    name => try(one(distinct([
      for g in data.cloudflare_account_api_token_permission_groups.openbao_edge.permission_groups :
      g.id if g.name == name && contains(g.scopes, "com.cloudflare.api.account")
    ])), null)
  }
}

resource "cloudflare_account_token" "openbao_edge" {
  account_id = var.account_id
  name       = "openbao-edge-terraform"

  policies = [{
    effect = "allow"
    permission_groups = [
      for name in local.openbao_edge_permission_group_names :
      { id = local.openbao_edge_permission_group_ids[name] }
    ]
    # アカウントスコープの権限のリソースキーは com.cloudflare.api.account.<id>
    # (edge.account にすると 1001 Token creation request was rejected になる。2026-12-07 実測)
    resources = jsonencode({
      "com.cloudflare.api.account.${var.account_id}" = "*"
    })
  }]

  # ローテーションは r2 トークンと同じく先に作ってから消す(無停止)。
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = alltrue([for id in local.openbao_edge_permission_group_ids : id != null])
      error_message = "Zero Trust / Access の権限グループが見つからない。プロバイダのトークンに Account: API Tokens = Read が無い可能性がある。"
    }
  }
}

# ID だけを BWS に保存する先の変数は variables.tf の
# `openbao_edge_api_token_bitwarden_id` に置く(既定は空で、空の間は openbao_edge の
# provider と Tunnel / Access のリソースを飛ばす)。

data "external" "openbao_edge_api_token" {
  count = var.openbao_edge_api_token_bitwarden_id != "" ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.openbao_edge_api_token_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

# 既存の provider(DNS / zone 設定 / R2)は触らない。Tunnel / Access だけこちらを使う。
provider "cloudflare" {
  alias = "openbao_edge"
  # 未設定のときは「形だけ満たす」値を入れる。空文字とハイフン入りは provider の
  # 検証で弾かれる(plan の時点で Invalid Attribute Value になった。40桁の英数字だけなら通る)。
  # このとき openbao_edge のリソースは count = 0 なので、この値は API に使われない。
  api_token = try(data.external.openbao_edge_api_token[0].result.value, "openbaoedgetokenplaceholder0000000000000")
}

output "openbao_edge_api_token" {
  description = "Tunnel / Access を管理する専用トークン。scripts/openbao-edge-token-sync.sh で BWS に保存する"
  sensitive   = true
  value       = cloudflare_account_token.openbao_edge.value
}
