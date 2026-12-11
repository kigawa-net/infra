data "external" "api_token" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.api_token_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

provider "cloudflare" {
  api_token = data.external.api_token.result.value
}

# ゾーン全体のSSL/TLSモードをIaCで固定する。
#
# min_tls_version は「現状値を取り込む」だけの目的で1.0のままにしない。
# Cloudflareの既定はTLS1.0だが、TLS1.0/1.1はRFC8996(2019)で正式に
# 廃止された規格で、現在のブラウザ・OS・TLSライブラリはほぼ1.2を要求する。
# 1.0を受け入れていても相互運用上の利点は無く、セキュリティ上の負債だけ
# が残るため desired state は1.2とする。
resource "cloudflare_zone_setting" "ssl" {
  zone_id    = var.zone_id
  setting_id = "ssl"
  value      = "full"
}

resource "cloudflare_zone_setting" "min_tls_version" {
  zone_id    = var.zone_id
  setting_id = "min_tls_version"
  value      = "1.2"
}

resource "cloudflare_zone_setting" "always_use_https" {
  zone_id    = var.zone_id
  setting_id = "always_use_https"
  value      = "on"
}

resource "cloudflare_zone_setting" "tls_1_3" {
  zone_id    = var.zone_id
  setting_id = "tls_1_3"
  value      = "on"
}

# Cloudflare Web Analytics（RUM）。2024-10-16 から既存の site があるため、
# 新規作成ではなく import して IaC 管理に取り込む。
# auto_install が有効で、ブラウザからの HTML に beacon が自動で入る。
import {
  to = cloudflare_web_analytics_site.kigawa_net
  id = "e9f30fd43ef4cc3d46050e34dad5c811/3c25d489b88c4cb4b9f149562d08efab"
}

resource "cloudflare_web_analytics_site" "kigawa_net" {
  account_id   = var.account_id
  zone_tag     = var.zone_id
  auto_install = true
}

# 管理ツール(kivra-dev)は RUM の計測対象から外す。auto_install が有効だと全 HTML に
# beacon が自動挿入され、kivra の CSP(`script-src 'self'`)に違反してコンソールエラーになる。
# CSP を緩める代わりに、計測不要のホストを除外ルールで外す(挿入自体が行われなくなる)。
resource "cloudflare_web_analytics_rule" "exclude_kivra_dev" {
  account_id = var.account_id
  ruleset_id = cloudflare_web_analytics_site.kigawa_net.ruleset.id
  host       = "kivra-dev.kigawa.net"
  inclusive  = false
  is_paused  = false
  paths      = ["*"]
}

# --- DNS records (hardware/dns/records.yaml から読む) ---
#
# 値は定義ファイルが唯一の情報源。キーは YAML の id（同名・同 type の重複を避ける）。
locals {
  dns = yamldecode(file("${path.module}/../dns/records.yaml"))

  public_records = {
    for r in local.dns.records : r.id => merge(r.public, { name = r.name })
    if try(r.public, null) != null
  }
}

resource "cloudflare_dns_record" "public" {
  for_each = local.public_records

  zone_id  = var.zone_id
  name     = each.value.name
  type     = each.value.type
  content  = each.value.content
  ttl      = try(each.value.ttl, 1)
  proxied  = try(each.value.proxied, false)
  priority = try(each.value.priority, null)

}

