# OpenBao の外部入口(kigawa-net/infra#469 Phase 2、設計
# docs/openbao-phase2-auth-design.md §1)。
#
# - Tunnel(ローカル管理)を作る。connector は bao-02 / bao-03 の cloudflared で、
#   credentials はこの state の outputs を hardware/bao-0X が
#   `terraform_remote_state` で読む(BWS にも git にも置かない)。
# - `bao.kigawa.net` の Access アプリ(既定 deny)と、CI 用 Service Token。
#   人間用の Google SSO ポリシーは IdP を用意してから別 PR で足す。
# - DNS の CNAME はこのファイルに**置かない**。内容が tunnel id に依存し、
#   `hardware/dns/records.yaml`(値の唯一の情報源)と循環するため、
#   tunnel id が確定した後の別 PR で records.yaml に足す。
#
# これらは専用トークン(openbao-edge-token.tf)で管理する。トークンが未発行
# (var.openbao_edge_api_token_bitwarden_id が空)の間は count = 0 にして飛ばす。
#
# connector を置くまで `bao.kigawa.net` は解決しないが、これは新規ホスト名なので
# 既存の経路(直 IP・bao-02/03.kigawa.net)には影響しない。

# Tunnel の secret。トークンの有無に関係なく作り、state に持つ
# (後で connector が渡す credentials の一部。削ると connector の credentials が変わる)。
resource "random_id" "openbao_tunnel_secret" {
  byte_length = 32
}

locals {
  openbao_edge_enabled = var.openbao_edge_api_token_bitwarden_id != ""
}

resource "cloudflare_zero_trust_tunnel_cloudflared" "openbao" {
  count = local.openbao_edge_enabled ? 1 : 0

  provider = cloudflare.openbao_edge

  account_id = var.account_id
  name       = "openbao"
  # ルール(connector の ingress)はノード側の config.yml に書く(設計 §1:
  # origin は https://127.0.0.1:8200、originRequest.originServerName は各ノードの FQDN)。
  config_src    = "local"
  tunnel_secret = random_id.openbao_tunnel_secret.b64_std
}

# CI が Access を通るための Service Token(設計 §1)。値は GitHub secrets に置く。
# これだけでは KV は読めない(OpenBao の JWT Role が別に要る)。
resource "cloudflare_zero_trust_access_service_token" "openbao_ci" {
  count = local.openbao_edge_enabled ? 1 : 0

  provider = cloudflare.openbao_edge

  account_id = var.account_id
  name       = "openbao-ci"
}

# 既定 deny。ポリシーが1つもないアプリは誰も通らないので、
# ここでは Service Token のみを通す。人間用(Google SSO)は後から足す。
resource "cloudflare_zero_trust_access_policy" "openbao_ci" {
  count = local.openbao_edge_enabled ? 1 : 0

  provider = cloudflare.openbao_edge

  account_id = var.account_id
  name       = "openbao-ci-allow-service-token"
  decision   = "non_identity"

  include = [{
    service_token = { token_id = cloudflare_zero_trust_access_service_token.openbao_ci[0].id }
  }]
}

resource "cloudflare_zero_trust_access_application" "openbao" {
  count = local.openbao_edge_enabled ? 1 : 0

  provider = cloudflare.openbao_edge

  account_id = var.account_id
  name       = "OpenBao"
  type       = "self_hosted"
  domain     = var.openbao_hostname

  # v5 の既定は true だが、既存アプリ(access.tf)と同じく現状 (false) を明示して差分を出さない。
  http_only_cookie_attribute = false

  policies = [{
    id         = cloudflare_zero_trust_access_policy.openbao_ci[0].id
    precedence = 1
  }]

  # ポリシー本体は cloudflare_zero_trust_access_policy 側で管理する(access.tf と同じ)。
  lifecycle {
    ignore_changes = [policies]
  }
}

output "openbao_tunnel" {
  description = "OpenBao 用 Tunnel。hardware/bao-0X が terraform_remote_state で読み、cloudflared の credentials に使う"
  sensitive   = true
  value = local.openbao_edge_enabled ? {
    id         = cloudflare_zero_trust_tunnel_cloudflared.openbao[0].id
    secret     = random_id.openbao_tunnel_secret.b64_std
    account_id = var.account_id
    hostname   = var.openbao_hostname
  } : null
}

output "openbao_access_service_token" {
  description = "bao.kigawa.net を Access 経由で叩くための Service Token。GitHub secrets に置く(設計 §1)"
  sensitive   = true
  value = local.openbao_edge_enabled ? {
    client_id     = cloudflare_zero_trust_access_service_token.openbao_ci[0].client_id
    client_secret = cloudflare_zero_trust_access_service_token.openbao_ci[0].client_secret
  } : null
}
