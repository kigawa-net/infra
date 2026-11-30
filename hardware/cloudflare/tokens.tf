# Cloudflare API トークンの Terraform 管理
#
# 対象: DNS-01 用の 3 トークン (bao-02 / bao-03 / cert-manager)。
#   - 権限は kigawa.net ゾーンの DNS Write のみ (従来の手作りトークンと同等)。
#   - bao 用は Client IP Filtering (公開 IP の /32) を付ける。漏れても他 IP からは使えない。
#   - cert-manager 用は IP 制限なし (k8s の egress IP が変わりうるため。必要になれば絞る)。
#
# 対象外:
#   - プロバイダ自身のトークン (var.api_token_bitwarden_id): 自分自身は自分で作れない (bootstrap)。
#     手動のまま。ただし下のトークンを作るには、このトークンに「API Tokens Edit」の
#     権限が要る。初回 apply の前にダッシュボードで足すこと (無ければ 403)。
#   - R2 の S3 互換キー (etcd-backup 用など): provider v4 に管理リソースが無いため手動のまま。
#
# 移行方針 (停止を避けるため 2 段階):
#   1. この PR ではトークンを作るだけ。利用側 (bao-02/bao-03 の bws、latte-ai の k8s Secret)
#      は変えない (古い手作りトークンが動き続けるので無停止)。
#   2. 別 PR で利用側を切替 (bws の値を更新するか terraform_remote_state 化)。
#      切替後に古い手作りトークンをダッシュボードで削除する。

data "cloudflare_api_token_permission_groups" "all" {}

resource "cloudflare_api_token" "bao_02_dns01" {
  name = "bao-02-dns01-terraform"

  policy {
    permission_groups = [
      data.cloudflare_api_token_permission_groups.all.zone["DNS Write"],
    ]
    resources = {
      "com.cloudflare.api.account.zone.${var.zone_id}" = "*"
    }
  }

  condition {
    request_ip {
      in = ["${var.bao_02_public_ip}/32"]
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "cloudflare_api_token" "bao_03_dns01" {
  name = "bao-03-dns01-terraform"

  policy {
    permission_groups = [
      data.cloudflare_api_token_permission_groups.all.zone["DNS Write"],
    ]
    resources = {
      "com.cloudflare.api.account.zone.${var.zone_id}" = "*"
    }
  }

  condition {
    request_ip {
      in = ["${var.bao_03_public_ip}/32"]
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "cloudflare_api_token" "cert_manager_dns01" {
  name = "cert-manager-dns01-terraform"

  policy {
    permission_groups = [
      data.cloudflare_api_token_permission_groups.all.zone["DNS Write"],
    ]
    resources = {
      "com.cloudflare.api.account.zone.${var.zone_id}" = "*"
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

output "bao_02_dns01_token" {
  description = "bao-02 の certbot DNS-01 用トークン。利用側切替まで state のみ (terraform output -raw で取得)"
  value       = cloudflare_api_token.bao_02_dns01.value
  sensitive   = true
}

output "bao_03_dns01_token" {
  description = "bao-03 の certbot DNS-01 用トークン。利用側切替まで state のみ"
  value       = cloudflare_api_token.bao_03_dns01.value
  sensitive   = true
}

output "cert_manager_dns01_token" {
  description = "cert-manager (latte-ai ClusterIssuer) の DNS-01 用トークン。利用側切替まで state のみ"
  value       = cloudflare_api_token.cert_manager_dns01.value
  sensitive   = true
}
