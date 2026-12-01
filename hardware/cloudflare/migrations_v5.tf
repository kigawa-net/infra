# Cloudflare provider v4 -> v5 の移行 (Phase 1)。
#
# v5 でリソース型が変わるため、既存の state を新しい型へ `moved` で移す。
# ゾーン設定は 1 リソースが 4 リソースに分かれるため import する。
# 旧 `cloudflare_zone_settings_override.kigawa_net` は、v5 の plan 前に
# 一度だけ `terraform state rm` で state から外す（PR 本文に手順）。

# --- DNS レコード: cloudflare_record.public -> cloudflare_dns_record.public ---

moved {
  from = cloudflare_record.public
  to   = cloudflare_dns_record.public
}

# --- Access: cloudflare_access_* -> cloudflare_zero_trust_access_* ---

moved {
  from = cloudflare_access_application.tsuchitsunagu_admin
  to   = cloudflare_zero_trust_access_application.tsuchitsunagu_admin
}

moved {
  from = cloudflare_access_policy.tsuchitsunagu_admin
  to   = cloudflare_zero_trust_access_policy.tsuchitsunagu_admin
}

# --- ゾーン設定: cloudflare_zone_settings_override -> cloudflare_zone_setting ---

import {
  to = cloudflare_zone_setting.ssl
  id = "${var.zone_id}/ssl"
}

import {
  to = cloudflare_zone_setting.min_tls_version
  id = "${var.zone_id}/min_tls_version"
}

import {
  to = cloudflare_zone_setting.always_use_https
  id = "${var.zone_id}/always_use_https"
}

import {
  to = cloudflare_zone_setting.tls_1_3
  id = "${var.zone_id}/tls_1_3"
}
