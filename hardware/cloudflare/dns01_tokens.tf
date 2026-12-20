# DNS-01 用の Cloudflare API トークンを Terraform で発行する
# (bao-02 / bao-03 の certbot、latte-ai の cert-manager 用)。
#
# 経緯: これまでダッシュボードで手作りし、Bitwarden Secrets に保存していた
# (bws の 592c8dfd-1622-47cb-abb9-b4f00103c2a3「bao-cloudflare-dns01-token」)。
# r2_tokens.tf / openbao-edge-token.tf と同じ cloudflare_account_token で発行し、
# 手作りトークンを段階的に置き換える (無停止のため、利用側の切替は別 PR)。
#
# 権限: kigawa.net ゾーンの DNS Write のみ (従来の手作りトークンと同等)。
#   - bao 用は Client IP Filtering (公開 IP の /32) を付ける。トークンが漏れても
#     他 IP からは使えない (openbao-node README「TLS」の方針)。
#   - cert-manager 用は IP 制限なし (k8s の egress IP が変わりうるため)。
#
# 値は作成時にしか API から返らない。控えは state と、利用側の保存先
# (bws / k8s Secret)。ローテーションは
#   terraform apply -replace='cloudflare_account_token.dns01["<key>"]'
# (create_before_destroy で新トークンを先に作る。旧トークンの削除は手動で行う)。

data "cloudflare_account_api_token_permission_groups" "dns01" {
  account_id = var.account_id
}

locals {
  # DNS Write はアカウント用・ゾーン用の2件が返る (openbao-edge-token.tf と同じ)。
  # このトークンはゾーンリソース (com.cloudflare.api.account.zone.*) で使うので、
  # ゾーンスコープの側を選ぶ。無ければ null にして precondition で止める。
  dns01_permission_group_id = try(one(distinct([
    for g in data.cloudflare_account_api_token_permission_groups.dns01.permission_groups :
    g.id if g.name == "DNS Write" && contains(g.scopes, "com.cloudflare.api.account.zone")
  ])), null)

  # ip = null なら IP 制限なし
  dns01_token_specs = {
    bao_02       = { ip = "${var.bao_02_public_ip}/32" }
    bao_03       = { ip = "${var.bao_03_public_ip}/32" }
    cert_manager = { ip = null }
  }
}

resource "cloudflare_account_token" "dns01" {
  for_each = local.dns01_token_specs

  account_id = var.account_id
  name       = "dns01-${each.key}-terraform"

  policies = [{
    effect = "allow"
    permission_groups = [
      { id = local.dns01_permission_group_id },
    ]
    resources = jsonencode({
      "com.cloudflare.api.account.zone.${var.zone_id}" = "*"
    })
  }]

  # condition は v5 では block ではなくネストした属性 (request_ip のオブジェクト)
  condition = each.value.ip != null ? {
    request_ip = {
      in = [each.value.ip]
    }
  } : null

  # ローテーション時に新トークンを作ってから旧トークンを消す (無停止)。
  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = local.dns01_permission_group_id != null
      error_message = "DNS Write (ゾーンスコープ) の権限グループが見つからない。プロバイダのトークンに Account: API Tokens = Read が無い可能性がある。"
    }
  }
}

output "dns01_tokens" {
  description = "用途名 => DNS-01 用 API トークンの値。利用側の切替 (bws / k8s Secret) まで state のみ"
  sensitive   = true
  value = {
    for key, token in cloudflare_account_token.dns01 : key => token.value
  }
}
