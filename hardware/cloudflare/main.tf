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
resource "cloudflare_zone_settings_override" "kigawa_net" {
  zone_id = var.zone_id

  settings {
    ssl              = "full"
    min_tls_version  = "1.2"
    always_use_https = "on"
    tls_1_3          = "on"
  }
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

resource "cloudflare_record" "public" {
  for_each = local.public_records

  zone_id  = var.zone_id
  name     = each.value.name
  type     = each.value.type
  content  = each.value.content
  ttl      = try(each.value.ttl, 1)
  proxied  = try(each.value.proxied, false)
  priority = try(each.value.priority, null)

  # 既存の手動レコードを取り込むためのフラグ。値の変更ではない。
  allow_overwrite = try(each.value.allow_overwrite, false)
}

