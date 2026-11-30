# Cloudflare Access: tsuchitsunagu-admin (workers.dev) の保護。
#
# 注意:
# - Access はアプリ内認証の代替(前段のゲート)。Access を外す(allowed_* を空にして apply する、
#   または destroy する)と、そのホストは Access による保護を失い公開状態になる。
#   アプリ側に認証が無い場合は特に注意すること。
# - staging には既存の Access があるため、既定では管理しない(access_manage_staging = false)。
#   管理する場合は事前に import が必要(手順は PR 本文を参照)。
# - allowed_emails / allowed_email_domains が両方空の間は、リソースを 0 件にして差分を出さない。
#
# provider v5: cloudflare_access_application / cloudflare_access_policy は
# cloudflare_zero_trust_access_application / cloudflare_zero_trust_access_policy に改名された。
# policy の application_id / precedence は廃止され、アプリ側の policies で紐付ける。

locals {
  access_envs = var.access_manage_staging ? ["prod", "dev", "staging"] : ["prod", "dev"]

  access_hosts = {
    for env in local.access_envs : env => var.access_admin_domains[env]
  }

  access_enabled = length(var.access_allowed_emails) + length(var.access_allowed_email_domains) > 0

  # v5 の include は「オブジェクトの集合」。email は 1 件ずつ、email_domain は domain を持つ。
  access_include = concat(
    [for e in var.access_allowed_emails : { email = { email = e } }],
    [for d in var.access_allowed_email_domains : { email_domain = { domain = d } }],
  )
}

resource "cloudflare_zero_trust_access_application" "tsuchitsunagu_admin" {
  for_each = local.access_enabled ? local.access_hosts : {}

  account_id                = var.account_id
  name                      = each.key == "staging" ? "tsuchitsunagu-admin-staging - Cloudflare Workers" : "tsuchitsunagu-admin-${each.key}"
  domain                    = each.value
  type                      = "self_hosted"
  session_duration          = var.access_session_duration
  allowed_idps              = var.access_allowed_idps
  auto_redirect_to_identity = var.access_auto_redirect_to_identity
  app_launcher_visible      = true

  # v4 では管理していなかったが、v5 の既定は true のため、現状 (false) を明示して差分を出さない。
  http_only_cookie_attribute = false

  # 既存の紐付けを維持する。
  policies = [{
    id         = cloudflare_zero_trust_access_policy.tsuchitsunagu_admin[each.key].id
    precedence = 1
  }]

  # v5 は policies の内容 (name/include など) をアプリ側にも展開して返すため、
  # ポリシー本体は cloudflare_zero_trust_access_policy 側で管理し、ここでは差分を見ない。
  lifecycle {
    ignore_changes = [policies]
  }
}

resource "cloudflare_zero_trust_access_policy" "tsuchitsunagu_admin" {
  for_each = local.access_enabled ? local.access_hosts : {}

  account_id = var.account_id
  name       = each.key == "staging" ? "tsuchitsunagu-admin-staging - Production" : "tsuchitsunagu-admin-${each.key}-allow"
  decision   = "allow"

  # include は OR 条件: メール・ドメインを 1 つの集合にまとめる。
  include = local.access_include
}
