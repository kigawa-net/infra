# 手動で作られていたレコードを IaC に取り込む。
#
# - ms_verification: Outlook/Microsoft のドメイン検証 TXT。
#   Cloudflare のレコード ID は a1dc426842f6d41d67ed4986d943d0e8。

import {
  to = cloudflare_dns_record.public["ms_verification"]
  id = "${var.zone_id}/a1dc426842f6d41d67ed4986d943d0e8"
}

# Cloudflare Email Routing の MX（手動作成）。records.yaml の mx_route1..3 に対応。
# 優先度は Cloudflare が設定した実値（63 / 79 / 36）。
import {
  to = cloudflare_dns_record.public["mx_route1"]
  id = "${var.zone_id}/d71f95a46058202d751e61f44606741c"
}

import {
  to = cloudflare_dns_record.public["mx_route2"]
  id = "${var.zone_id}/352c0e02e75b251d0e1328c34dc59506"
}

import {
  to = cloudflare_dns_record.public["mx_route3"]
  id = "${var.zone_id}/ca87d9d17e7055cafae8dd54785583d9"
}
