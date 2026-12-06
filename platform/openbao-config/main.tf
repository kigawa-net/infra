# OpenBao の CI 認証(kigawa-net/infra#469 Phase 2、設計 §2 / §3)。
#
# - auth/jwt-github(GitHub Actions の OIDC)と、repository + ref ごとの Role / Policy。
# - **適用は人間だけ**(設計 §5)。VAULT_ADDR / VAULT_TOKEN に管理者の短命 token を入れて
#   `./platform/run.sh openbao-config plan|apply` する。CI は fmt / validate のみ
#   (.github/workflows/terraform-v2.yml の detect がこのディレクトリを除外している)。
# - 既存の kv/ マウント・既存の OIDC 管理者(auth/oidc-google 等)には触らない。
#   それらを管理下に置くのは import を含む次の段階(README「今後の予定」)。

locals {
  ci = { for name, r in var.ci_roles : name => {
    repository  = r.repository
    ref         = r.ref
    repo_short  = element(split("/", r.repository), length(split("/", r.repository)) - 1)
    ref_short   = element(split("/", r.ref), length(split("/", r.ref)) - 1)
    policy_name = "ci-${name}"
  } }
}

# GitHub Actions の OIDC(設計 §2)。audience は workflow 側の
# ACTIONS_ID_TOKEN_REQUEST_URL の audience= と一致させる必要がある。
resource "vault_jwt_auth_backend" "github" {
  path               = var.jwt_auth_path
  type               = "jwt"
  oidc_discovery_url = "https://token.actions.githubusercontent.com"
  description        = "GitHub Actions の OIDC(#469 Phase 2)"
}

# Policy は読み取りだけ(設計 §3)。Vault の policy は既定 deny なので、
# 書き込み・sys/*・auth/*・他の repo/ref はここに書かなければ通らない。
resource "vault_policy" "ci" {
  for_each = local.ci
  name     = each.value.policy_name

  policy = <<-EOT
    # CI は自 repo / 自 ref の KV だけ読む(#469 Phase 2 §3)。書き込みは人間だけ。
    path "kv/data/ci/${each.value.repo_short}/${each.value.ref_short}/*" {
      capabilities = ["read"]
    }
    path "kv/metadata/ci/${each.value.repo_short}/${each.value.ref_short}/*" {
      capabilities = ["read", "list"]
    }
  EOT
}

resource "vault_jwt_auth_backend_role" "ci" {
  for_each = local.ci

  backend    = vault_jwt_auth_backend.github.path
  role_name  = each.key
  user_claim = "repository"

  # audience は workflow 側の ACTIONS_ID_TOKEN_REQUEST_URL の audience= と一致させる
  # (設計 §2)。backend ではなく role 側の引数(provider v5)。
  bound_audiences = [var.jwt_audience]

  # sub の glob は使わない(設計 §2)。repository と ref のみを固定する。
  bound_claims = {
    repository = each.value.repository
    ref        = each.value.ref
  }

  token_policies          = [vault_policy.ci[each.key].name]
  token_ttl               = var.ci_token_ttl
  token_max_ttl           = var.ci_token_max_ttl
  token_no_default_policy = true
}
