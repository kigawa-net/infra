# OpenBao の CI 認証(kigawa-net/infra#469 Phase 2、設計 §2 / §3)。
#
# - auth/jwt-github(GitHub Actions の OIDC)と、repository + ref ごとの Role / Policy。
# - **適用は CI(WIF。設計 §5)**。CI が GitHub OIDC で `terraform` Role に login し、
#   短命 token で plan/apply する。管理者 token は使わない(初回の Bootstrap を除く)。
#   PR では走らない(terraform-v2.yml の detect もこのディレクトリを除外)。
# - 既存の kv/ マウント・既存の OIDC 管理者(auth/oidc-google 等)には触らない。
#   それらを管理下に置くのは import を含む次の段階(README「今後の予定」)。

locals {
  ci = { for name, r in var.ci_roles : name => {
    repository = r.repository
    ref        = r.ref
    repo_short = element(split("/", r.repository), length(split("/", r.repository)) - 1)
    # 既定は repo_short。同名リポジトリ(kigawa-net/infra と OneServerMC/infra 等)で
    # KV のパスが衝突するときだけ kv_repo で上書きする(kv/data/ci/<kv_repo>/<ref>)。
    kv_repo     = coalesce(r.kv_repo, element(split("/", r.repository), length(split("/", r.repository)) - 1))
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
    path "kv/data/ci/${each.value.kv_repo}/${each.value.ref_short}/*" {
      capabilities = ["read"]
    }
    path "kv/metadata/ci/${each.value.kv_repo}/${each.value.ref_short}/*" {
      capabilities = ["read", "list"]
    }
  EOT
}

resource "vault_jwt_auth_backend_role" "ci" {
  for_each = local.ci

  backend    = vault_jwt_auth_backend.github.path
  role_name  = each.key
  user_claim = "repository"

  # 省略するとサーバ側が oidc 扱いにし、allowed_redirect_uris を要求する(400)。
  # CI の JWT で使うので jwt を明示する(2026-12-08 に dev サーバで実測)。
  role_type = "jwt"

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

# Terraform 自身がこの root を管理するための Role / Policy(WIF。設計 §5)。
#
# - CI は GitHub OIDC の JWT で login し、この Policy だけを付けた短命 token を取る。
#   管理者 token は使わない。bound_claims は repository + ref=main に固定するので、
#   fork や PR の ref では login 自体が失敗する(PR では plan も走らない)。
# - 管理対象は jwt-github backend と ci-* / terraform の Role・Policy だけ。
#   KV・既存の OIDC・他の backend には触れない(既定 deny)。
# - 初回(backend 自体が無い間)は login できないので、人間が管理者 token で
#   apply する(README「初回の Bootstrap」)。2回目からは CI がやる。
resource "vault_policy" "terraform" {
  name = "terraform"

  policy = <<-EOT
    # jwt-github backend の有効化・設定・tune
    path "sys/auth/${var.jwt_auth_path}" {
      capabilities = ["create", "read", "update", "delete", "sudo"]
    }
    # backend の存在確認と tune の読み取り(refresh 時に読む。一覧は出さない)
    path "sys/mounts/auth/${var.jwt_auth_path}" {
      capabilities = ["read"]
    }
    path "sys/mounts/auth/${var.jwt_auth_path}/tune" {
      capabilities = ["read"]
    }
    # backend の設定と Role の管理
    path "auth/${var.jwt_auth_path}/*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    # この module が作る Policy の管理
    path "sys/policies/acl/ci-*" {
      capabilities = ["create", "read", "update", "delete", "list"]
    }
    path "sys/policies/acl/terraform" {
      capabilities = ["create", "read", "update", "delete"]
    }
    # provider が refresh 時に limited child token を作るのに使う。
    # 子は自分の Policy の範囲しか持てない(sudo を付けない)ので権限拡大にはならない。
    path "auth/token/create" {
      capabilities = ["update"]
    }
  EOT
}

resource "vault_jwt_auth_backend_role" "terraform" {
  backend    = vault_jwt_auth_backend.github.path
  role_name  = "terraform"
  user_claim = "repository"

  # 省略するとサーバ側が oidc 扱いにし、allowed_redirect_uris を要求する(400)。
  role_type = "jwt"

  bound_audiences = [var.jwt_audience]

  # main の push / main からの手動実行だけが login できる。
  # PR の ref(refs/pull/*)や fork では login 自体が失敗する。
  bound_claims = {
    repository = var.terraform_repository
    ref        = var.terraform_ref
  }

  token_policies          = [vault_policy.terraform.name]
  token_ttl               = var.terraform_token_ttl
  token_max_ttl           = var.terraform_token_max_ttl
  token_no_default_policy = true
}
