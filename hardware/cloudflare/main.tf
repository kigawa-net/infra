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

# Cloudflare Web Analytics（RUM）の自動注入を有効にする。
# 2026-11-28 の公開時点ではゾーン全体で無効だった（beacon が注入されない）。
# 2026-11-30 に API トークンへ Account:Web Analytics:Edit を追加したので、IaC で site を作る
# （権限が無いと apply が Authentication error 10000 で失敗する。plan は通るので注意）。
# 既に site が存在する場合は `terraform import <account_id>/<site_tag>` が必要。
resource "cloudflare_web_analytics_site" "kigawa_net" {
  account_id   = var.account_id
  zone_tag     = var.zone_id
  auto_install = true
}

# --- A records ---

resource "cloudflare_record" "base" {
  zone_id = var.zone_id
  name    = "base"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "diver" {
  zone_id = var.zone_id
  name    = "diver"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "ftb" {
  zone_id = var.zone_id
  name    = "ftb"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "harbor" {
  zone_id = var.zone_id
  name    = "harbor"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "k8s" {
  zone_id = var.zone_id
  name    = "k8s"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "web_base" {
  zone_id = var.zone_id
  name    = "web-base"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = true
}

resource "cloudflare_record" "latte_dev" {
  zone_id = var.zone_id
  name    = "latte-dev"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
  # 手動で同じ名前のレコードがある場合、既存レコードをTerraformに取り込む。
  allow_overwrite = true
}


# --- A records (DNS-only, proxied=false) ---

# Cloudflare はプライベート IP(10.0.0.240)の A レコードを許可しないため、
# el4s-realtime と同じく base(ionos、TCP 素通し)経由にする。Host の振り分けは HAProxy Ingress。
resource "cloudflare_record" "el4s" {
  zone_id = var.zone_id
  name    = "el4s"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "el4s_realtime" {
  zone_id = var.zone_id
  name    = "el4s-realtime"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "wildcard" {
  zone_id = var.zone_id
  name    = "*"
  type    = "CNAME"
  content = "web-base.kigawa.net"
  ttl     = 1
  proxied = true
}

resource "cloudflare_record" "apex" {
  zone_id = var.zone_id
  name    = "kigawa.net"
  type    = "CNAME"
  content = "web-base.kigawa.net"
  ttl     = 1
  proxied = true
}

# el-6（ドパ戦）のドメイン。2026-11-28 に el-6.kigawa.net から dopaikusa.kigawa.net へ変更した。
# 以前はワイルドカードだけで解決していたが、正規ホストと旧ホスト（アプリが 308 で転送する）を
# Terraform で明示する。Cloudflare 経由（ワイルドカードと同じ web-base）で、
# TLS は *.kigawa.net の証明書を使う。
resource "cloudflare_record" "dopaikusa" {
  zone_id = var.zone_id
  name    = "dopaikusa"
  type    = "CNAME"
  content = "web-base.kigawa.net"
  ttl     = 1
  proxied = true
  # 同名レコードが手動で存在していても、内容が同じなので取り込む
  allow_overwrite = true
}

resource "cloudflare_record" "el_6" {
  zone_id = var.zone_id
  name    = "el-6"
  type    = "CNAME"
  content = "web-base.kigawa.net"
  ttl     = 1
  proxied = true
  allow_overwrite = true
}

resource "cloudflare_record" "kizuna" {
  zone_id = var.zone_id
  name    = "kizuna"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "codingcraft_test" {
  zone_id = var.zone_id
  name    = "codingcraft-test"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "mc" {
  zone_id = var.zone_id
  name    = "mc"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "nextcloud" {
  zone_id = var.zone_id
  name    = "nextcloud"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "ssh" {
  zone_id = var.zone_id
  name    = "ssh"
  type    = "CNAME"
  content = "base.kigawa.net"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "codingcraft_dev" {
  zone_id = var.zone_id
  name    = "codingcraft-dev"
  type    = "A"
  content = "74.208.55.86"
  ttl     = 1
  proxied = false
  # 同名のレコードが、すでに手動で存在する(内容は同じ)。state に無いので、apply が「already exists」で失敗し続ける。
  # 上書きして取り込む(内容は同じなので、実際の DNS は変わらない)。
  allow_overwrite = true
}

# --- MX ---

resource "cloudflare_record" "mx" {
  zone_id  = var.zone_id
  name     = "kigawa.net"
  type     = "MX"
  content  = "kigawa.sakura.ne.jp"
  priority = 0
  ttl      = 1
}

# --- TXT (ACME DNS-01 challenge records are intentionally excluded ---
# --- here: certbot/acme.sh creates and deletes them dynamically,   ---
# --- so managing them via Terraform would fight the ACME client.) ---

resource "cloudflare_record" "atproto" {
  zone_id = var.zone_id
  name    = "_atproto"
  type    = "TXT"
  content = "\"did=did:plc:akaxu3viygesttyih7nevcgk\""
  ttl     = 1
}

resource "cloudflare_record" "discord" {
  zone_id = var.zone_id
  name    = "_discord"
  type    = "TXT"
  content = "\"dh=506b0be919d51deb7c082fbebe39aa62dad603fb\""
  ttl     = 1
}

resource "cloudflare_record" "dmarc" {
  zone_id = var.zone_id
  name    = "_dmarc"
  type    = "TXT"
  content = "v=DMARC1; p=quarantine; aspf=r; adkim=r"
  ttl     = 1
}

resource "cloudflare_record" "spf" {
  zone_id = var.zone_id
  name    = "kigawa.net"
  type    = "TXT"
  content = "\"v=spf1 a:www2160.sakura.ne.jp mx include:freee.co.jp ~all\""
  ttl     = 1
}

resource "cloudflare_record" "google_site_verification" {
  zone_id = var.zone_id
  name    = "kigawa.net"
  type    = "TXT"
  content = "google-site-verification=3lzpJLM259kL4oLJDOQOwBTX8p1oPaOzrTix8eM5JZM"
  ttl     = 3600
}

resource "cloudflare_record" "dkim" {
  zone_id = var.zone_id
  name    = "rs20240819._domainkey"
  type    = "TXT"
  content = "v=DKIM1; k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAu99alb+1txhBtW+cQ3Cq12bPZMD1mZ5IDYgV/sh73cb+QV6l/WvXGuea0ew1woNvobLKByA6SCSliI4sibQ1V8Yh/A3zC/IOxccUu0hmd36BalMXbarKX9UZRMARcd1mrsmQ+4VLXyHj7RkDHgaiprHduobs6/qUZWgFkRjH1CCDbgc08Cd6sxc2APwlynJO/zNCdnQx+kNaMTz9I3Xtf2tU9xbZWJur2UcQfbSKs0Z3ZY+5pkRFpspMDCAWDQb/nZNaMd0ADaZVkMmqu0BxX7EBbjoUZ39I3uYZBIVuTw6+iuVzZ+sLhkpQOefcQ0CyZ3n4PThCx2YWE2OyZaQ4gQIDAQAB"
  ttl     = 1
}

## --- Zero Trust / Access Gateway Beacon ---
##
## Cloudflare Zero Trust Access Gateway が WASM ファイルに Beacon を自動注入し、
## ブラウザで "Uncaught (in promise) Error: Failed to fetch a WASM file: 404"
## や "Uncaught (in promise) JsException: TypeError: Failed to fetch" が
## 発生していたため、Beacon を無効化する。
##
## 参照: https://developers.cloudflare.com/cloudflare-one/operations/load-balance/beacon/
#resource "cloudflare_zero_trust_settings" "kigawa_net" {
#  account_id = var.account_id
#
#  settings {
#    beacon {
#      enabled = false
#    }
#  }
#}

# --- OpenBao node A records ---

resource "cloudflare_record" "bao_02" {
  zone_id = var.zone_id
  name    = "bao-02"
  type    = "A"
  content = "207.231.111.196"
  ttl     = 1
  proxied = false
}

resource "cloudflare_record" "bao_03" {
  zone_id = var.zone_id
  name    = "bao-03"
  type    = "A"
  content = "143.203.220.195"
  ttl     = 1
  proxied = false
}
