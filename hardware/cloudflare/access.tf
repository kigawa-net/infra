# Cloudflare Access: tsuchitsunagu-admin (workers.dev) の保護。
#
# 注意:
# - Access はアプリ内認証の代替(前段のゲート)。Access を外す(allowed_* を空にして apply する、
#   または destroy する)と、そのホストは Access による保護を失い公開状態になる。
#   アプリ側に認証が無い場合は特に注意すること。
# - staging には既存の Access があるため、既定では管理しない(access_manage_staging = false)。
#   管理する場合は事前に import が必要(手順は PR 本文を参照)。
# - allowed_emails / allowed_email_domains が両方空の間は、リソースを 0 件にして差分を出さない。

locals {
  access_envs = var.access_manage_staging ? ["prod", "dev", "staging"] : ["prod", "dev"]

  access_hosts = {
    for env in local.access_envs : env => var.access_admin_domains[env]
  }

  access_enabled = length(var.access_allowed_emails) + length(var.access_allowed_email_domains) > 0
}

resource "cloudflare_access_application" "tsuchitsunagu_admin" {
  for_each = local.access_enabled ? local.access_hosts : {}

  account_id                = var.account_id
  name                      = each.key == "staging" ? "tsuchitsunagu-admin-staging - Cloudflare Workers" : "tsuchitsunagu-admin-${each.key}"
  domain                    = each.value
  type                      = "self_hosted"
  session_duration          = var.access_session_duration
  allowed_idps              = var.access_allowed_idps
  auto_redirect_to_identity = var.access_auto_redirect_to_identity
  app_launcher_visible      = true
}

resource "cloudflare_access_policy" "tsuchitsunagu_admin" {
  for_each = local.access_enabled ? local.access_hosts : {}

  account_id = var.account_id
  # staging の既存ポリシーは reusable (アプリに紐付かない) ため application_id / precedence は null
  application_id = each.key == "staging" ? null : cloudflare_access_application.tsuchitsunagu_admin[each.key].id
  name           = each.key == "staging" ? "tsuchitsunagu-admin-staging - Production" : "tsuchitsunagu-admin-${each.key}-allow"
  precedence     = each.key == "staging" ? null : 1
  decision       = "allow"

  # include は OR 条件: メール・ドメインそれぞれ1ブロックにまとめる
  dynamic "include" {
    for_each = length(var.access_allowed_emails) > 0 ? [1] : []
    content {
      email = var.access_allowed_emails
    }
  }

  dynamic "include" {
    for_each = length(var.access_allowed_email_domains) > 0 ? [1] : []
    content {
      email_domain = var.access_allowed_email_domains
    }
  }
}
