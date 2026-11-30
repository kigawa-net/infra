# 手動で作られていたレコードを IaC に取り込む。
#
# - ms_verification: Outlook/Microsoft のドメイン検証 TXT。
#   Cloudflare のレコード ID は a1dc426842f6d41d67ed4986d943d0e8。

import {
  to = cloudflare_dns_record.public["ms_verification"]
  id = "${var.zone_id}/a1dc426842f6d41d67ed4986d943d0e8"
}
