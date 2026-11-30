# Phase 2: 個別リソースから for_each へ移す (値は変えない)。

moved {
  from = cloudflare_record.base
  to   = cloudflare_record.public["base"]
}

moved {
  from = cloudflare_record.diver
  to   = cloudflare_record.public["diver"]
}

moved {
  from = cloudflare_record.ftb
  to   = cloudflare_record.public["ftb"]
}

moved {
  from = cloudflare_record.harbor
  to   = cloudflare_record.public["harbor"]
}

moved {
  from = cloudflare_record.k8s
  to   = cloudflare_record.public["k8s"]
}

moved {
  from = cloudflare_record.web_base
  to   = cloudflare_record.public["web_base"]
}

moved {
  from = cloudflare_record.latte_dev
  to   = cloudflare_record.public["latte_dev"]
}

moved {
  from = cloudflare_record.el4s
  to   = cloudflare_record.public["el4s"]
}

moved {
  from = cloudflare_record.el4s_realtime
  to   = cloudflare_record.public["el4s_realtime"]
}

moved {
  from = cloudflare_record.wildcard
  to   = cloudflare_record.public["wildcard"]
}

moved {
  from = cloudflare_record.apex
  to   = cloudflare_record.public["apex"]
}

moved {
  from = cloudflare_record.dopaikusa
  to   = cloudflare_record.public["dopaikusa"]
}

moved {
  from = cloudflare_record.el_6
  to   = cloudflare_record.public["el_6"]
}

moved {
  from = cloudflare_record.kizuna
  to   = cloudflare_record.public["kizuna"]
}

moved {
  from = cloudflare_record.codingcraft_test
  to   = cloudflare_record.public["codingcraft_test"]
}

moved {
  from = cloudflare_record.mc
  to   = cloudflare_record.public["mc"]
}

moved {
  from = cloudflare_record.nextcloud
  to   = cloudflare_record.public["nextcloud"]
}

moved {
  from = cloudflare_record.ssh
  to   = cloudflare_record.public["ssh"]
}

moved {
  from = cloudflare_record.codingcraft_dev
  to   = cloudflare_record.public["codingcraft_dev"]
}

moved {
  from = cloudflare_record.mx
  to   = cloudflare_record.public["mx"]
}

moved {
  from = cloudflare_record.atproto
  to   = cloudflare_record.public["atproto"]
}

moved {
  from = cloudflare_record.discord
  to   = cloudflare_record.public["discord"]
}

moved {
  from = cloudflare_record.dmarc
  to   = cloudflare_record.public["dmarc"]
}

moved {
  from = cloudflare_record.spf
  to   = cloudflare_record.public["spf"]
}

moved {
  from = cloudflare_record.google_site_verification
  to   = cloudflare_record.public["google_site_verification"]
}

moved {
  from = cloudflare_record.dkim
  to   = cloudflare_record.public["dkim"]
}

moved {
  from = cloudflare_record.bao_02
  to   = cloudflare_record.public["bao_02"]
}

moved {
  from = cloudflare_record.bao_03
  to   = cloudflare_record.public["bao_03"]
}
