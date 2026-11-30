# Cloudflare 上の実レコードと records.yaml の差分検知。
#
# - provider v5 の cloudflare_dns_records で、ゾーンの全レコードを読む。
# - records.yaml の public と比較し、余計なレコード・欠けているレコード・
#   同名同 type の重複を check で警告する。check は plan/apply を止めない
#   (差分を直す apply を妨げないため。cloudflare-apply.yml が要約に出す)。
#
# 比較対象外:
#   - NS: ゾーンの委任 (Cloudflare 管理)
#   - _acme-challenge.*: certbot/acme.sh が動的に作る
#   - AAAA 100::: Cloudflare Workers のカスタムドメインが作るプレースホルダ

data "cloudflare_dns_records" "all" {
  zone_id = var.zone_id
}

locals {
  zone_name = keys(local.dns.zones)[0]

  dns_actual = [
    for r in data.cloudflare_dns_records.all.result : r
    if r.type != "NS"
    && !startswith(r.name, "_acme-challenge.")
    && !(r.type == "AAAA" && r.content == "100::")
  ]

  # TXT は API が引用符付きで返すことがあるため、比較時は外す。
  # CNAME などは末尾のドットを外して比較する。
  dns_actual_norm = [
    for r in local.dns_actual : {
      id      = r.id
      name    = trimsuffix(r.name, ".")
      type    = r.type
      content = r.type == "TXT" ? trim(r.content, "\"") : trimsuffix(r.content, ".")
      proxied = try(r.proxied, false)
    }
  ]

  dns_expected = [
    for id, r in local.public_records : {
      id = id
      name = (
        r.name == "@" || r.name == local.zone_name ? local.zone_name :
        endswith(r.name, ".") ? trimsuffix(r.name, ".") :
        "${r.name}.${local.zone_name}"
      )
      type    = r.type
      content = r.type == "TXT" ? trim(r.content, "\"") : trimsuffix(r.content, ".")
      proxied = try(r.proxied, false)
    }
  ]

  dns_key = { for r in local.dns_actual_norm : r.id => "${r.name}|${r.type}|${r.content}|${r.proxied}" }

  dns_expected_keys = toset([
    for r in local.dns_expected : "${r.name}|${r.type}|${r.content}|${r.proxied}"
  ])
  dns_actual_keys = toset([
    for r in local.dns_actual_norm : "${r.name}|${r.type}|${r.content}|${r.proxied}"
  ])

  dns_extra = [
    for r in local.dns_actual_norm : r
    if !contains(local.dns_expected_keys, "${r.name}|${r.type}|${r.content}|${r.proxied}")
  ]

  dns_missing = [
    for r in local.dns_expected : r
    if !contains(local.dns_actual_keys, "${r.name}|${r.type}|${r.content}|${r.proxied}")
  ]

  dns_actual_groups = {
    for r in local.dns_actual_norm : "${r.name}|${r.type}" => r...
  }
  dns_expected_groups = {
    for r in local.dns_expected : "${r.name}|${r.type}" => r...
  }

  dns_duplicates = [
    for k, rs in local.dns_actual_groups : {
      name     = rs[0].name
      type     = rs[0].type
      actual   = length(rs)
      expected = length(try(local.dns_expected_groups[k], []))
    } if length(rs) > length(try(local.dns_expected_groups[k], []))
  ]

  dns_drift = length(local.dns_extra) + length(local.dns_missing) + length(local.dns_duplicates) > 0
}

check "dns_drift" {
  assert {
    condition     = length(local.dns_extra) == 0
    error_message = "records.yaml に無いレコードがある: ${jsonencode(local.dns_extra)}"
  }

  assert {
    condition     = length(local.dns_missing) == 0
    error_message = "records.yaml にあるが Cloudflare に無い (または値が違う) レコードがある: ${jsonencode(local.dns_missing)}"
  }

  assert {
    condition     = length(local.dns_duplicates) == 0
    error_message = "同名・同 type のレコードが records.yaml より多い: ${jsonencode(local.dns_duplicates)}"
  }
}

output "drift" {
  description = "records.yaml と Cloudflare の実レコードの差分"
  value = {
    drift      = local.dns_drift
    extra      = local.dns_extra
    missing    = local.dns_missing
    duplicates = local.dns_duplicates
    # 旧 workflow との互換 (余計なレコード一覧)
    records = local.dns_extra
  }
}
