# Cloudflare provider v4 -> v5 の移行 (Phase 1)。
#
# v5 でリソース型が変わるため、既存の state を新しい型へ `moved` で移す。
# 値は変えない。plan が No changes になることを合格条件にする。
#
# 参考: https://registry.terraform.io/providers/cloudflare/cloudflare/latest/docs/guides/version-5-upgrade

# --- DNS レコード: cloudflare_record -> cloudflare_dns_record ---

moved {
  from = cloudflare_record.base
  to   = cloudflare_dns_record.base
}

moved {
  from = cloudflare_record.diver
  to   = cloudflare_dns_record.diver
}

moved {
  from = cloudflare_record.ftb
  to   = cloudflare_dns_record.ftb
}

moved {
  from = cloudflare_record.harbor
  to   = cloudflare_dns_record.harbor
}

moved {
  from = cloudflare_record.k8s
  to   = cloudflare_dns_record.k8s
}

moved {
  from = cloudflare_record.web_base
  to   = cloudflare_dns_record.web_base
}

moved {
  from = cloudflare_record.latte_dev
  to   = cloudflare_dns_record.latte_dev
}

moved {
  from = cloudflare_record.el4s
  to   = cloudflare_dns_record.el4s
}

moved {
  from = cloudflare_record.el4s_realtime
  to   = cloudflare_dns_record.el4s_realtime
}

moved {
  from = cloudflare_record.wildcard
  to   = cloudflare_dns_record.wildcard
}

moved {
  from = cloudflare_record.apex
  to   = cloudflare_dns_record.apex
}

moved {
  from = cloudflare_record.dopaikusa
  to   = cloudflare_dns_record.dopaikusa
}

moved {
  from = cloudflare_record.el_6
  to   = cloudflare_dns_record.el_6
}

moved {
  from = cloudflare_record.kizuna
  to   = cloudflare_dns_record.kizuna
}

moved {
  from = cloudflare_record.codingcraft_test
  to   = cloudflare_dns_record.codingcraft_test
}

moved {
  from = cloudflare_record.mc
  to   = cloudflare_dns_record.mc
}

moved {
  from = cloudflare_record.nextcloud
  to   = cloudflare_dns_record.nextcloud
}

moved {
  from = cloudflare_record.ssh
  to   = cloudflare_dns_record.ssh
}

moved {
  from = cloudflare_record.codingcraft_dev
  to   = cloudflare_dns_record.codingcraft_dev
}

moved {
  from = cloudflare_record.mx
  to   = cloudflare_dns_record.mx
}

moved {
  from = cloudflare_record.atproto
  to   = cloudflare_dns_record.atproto
}

moved {
  from = cloudflare_record.discord
  to   = cloudflare_dns_record.discord
}

moved {
  from = cloudflare_record.dmarc
  to   = cloudflare_dns_record.dmarc
}

moved {
  from = cloudflare_record.spf
  to   = cloudflare_dns_record.spf
}

moved {
  from = cloudflare_record.google_site_verification
  to   = cloudflare_dns_record.google_site_verification
}

moved {
  from = cloudflare_record.dkim
  to   = cloudflare_dns_record.dkim
}

moved {
  from = cloudflare_record.bao_02
  to   = cloudflare_dns_record.bao_02
}

moved {
  from = cloudflare_record.bao_03
  to   = cloudflare_dns_record.bao_03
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
#
# v5 では 1 リソースが複数設定をまとめる形が無くなり、設定ごとのリソースになった。
# 既存の state は「破棄せずに忘れる」(destroy = false)、4 つの設定を import する。

removed {
  from = cloudflare_zone_settings_override.kigawa_net

  lifecycle {
    destroy = false
  }
}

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
