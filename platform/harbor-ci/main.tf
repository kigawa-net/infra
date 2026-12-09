# Phase 1: 既存クレデンシャルの配布 (Harbor 側は触らない)。
#
# BWS の harbor-user/harbor-pass (robot$forgejo-ci の実体と同一と想定) を
# data source として読み、kigawa-net org の対象リポジトリへ配布する。
# admin-panel build-push は現状 secrets.HARBOR_PASS のみ参照・ユーザー名直書き
# なので、HARBOR_USERNAME も併せて配布し、workflow 側の切替 PR で
# secrets.HARBOR_USER を使うようにする。ai-scheduler は現状 BWS 直読み
# (BWS_ACCESS_TOKEN が失効すると CI 全滅) なので、配布後は cd.yml を
# secrets.HARBOR_* 参照に切替え、BWS 依存を外せる。

data "bitwarden-secrets_secret" "existing_harbor_user" {
  id = var.existing_harbor_user_bws_id
}

data "bitwarden-secrets_secret" "existing_harbor_pass" {
  id = var.existing_harbor_pass_bws_id
}

locals {
  # Phase 2 有効時はロボットの値を、無効時 (Phase 1) は既存 BWS の値を使う。
  # github_actions_secret は値が変われば自動で更新されるため、Phase 1→2 の
  # 切替は enable_harbor_robot を true にして apply するだけで配布先まで
  # 切り替わる (利用側 workflow の参照名は HARBOR_USERNAME/HARBOR_PASSWORD
  # で不変)。
  ci_username = var.enable_harbor_robot ? format("robot$%s", var.robot_name) : data.bitwarden-secrets_secret.existing_harbor_user.value
  ci_password = var.enable_harbor_robot ? random_password.ci_robot_secret[0].result : data.bitwarden-secrets_secret.existing_harbor_pass.value
}

# --- Phase 2: Harbor システムロボット (既定無効) ---

resource "random_password" "ci_robot_secret" {
  count   = var.enable_harbor_robot ? 1 : 0
  length  = 32
  special = false
}

# システムレベルロボット。library プロジェクトへの push/pull を許可する。
# 既存 robot$forgejo-ci と同等権限を想定。Harbor の権限モデル変更時は
# apply 前に `terraform plan` で差分を確認すること。古いロボットの削除は
# 利用側切替後にダッシュボードから手動で行う (誤って CI を止めないため
# Terraform 管理外)。
resource "harbor_robot_account" "ci_push" {
  count       = var.enable_harbor_robot ? 1 : 0
  name        = var.robot_name
  description = "GitHub Actions CI push 用 (kigawa-net/infra platform/harbor-ci Phase 2 管理)"
  level       = "system"
  duration    = -1 # 無期限 (ローテーションは random_password 置換で行う)

  secret = random_password.ci_robot_secret[0].result

  permissions {
    kind      = "project"
    namespace = "library"
    access {
      action   = "push"
      resource = "repository"
    }
    access {
      action   = "pull"
      resource = "repository"
    }
  }
}

# Phase 2 ロボットのシークレットを BWS に保存 (broker/admin-panel server や
# 将来の利用者が BWS 経由で読めるようにする。Phase 1 では作らない)。
resource "bitwarden-secrets_secret" "ci_robot_user" {
  count      = var.enable_harbor_robot ? 1 : 0
  key        = "harbor-ci-push-user"
  value      = format("robot$%s", var.robot_name)
  project_id = var.bws_project_id
  note       = "Harbor CI push ロボットのユーザー名 (kigawa-net/infra platform/harbor-ci Phase 2 管理)"
}

resource "bitwarden-secrets_secret" "ci_robot_pass" {
  count      = var.enable_harbor_robot ? 1 : 0
  key        = "harbor-ci-push-pass"
  value      = random_password.ci_robot_secret[0].result
  project_id = var.bws_project_id
  note       = "Harbor CI push ロボットのシークレット (kigawa-net/infra platform/harbor-ci Phase 2 管理)"
}

# --- GitHub Actions secrets への配布 (Phase 1/2 共通) ---

# admin-panel: build-push.yml が Login to Harbor で使う。
# 現状は HARBOR_PASS のみ・ユーザー名は workflow 直書き (robot$forgejo-ci)。
# 配布後に workflow を ${{ secrets.HARBOR_USERNAME }} 参照へ変える PR を出す。
resource "github_actions_secret" "admin_panel_harbor_username" {
  repository      = "admin-panel"
  secret_name     = "HARBOR_USERNAME"
  plaintext_value = local.ci_username
}

resource "github_actions_secret" "admin_panel_harbor_password" {
  repository      = "admin-panel"
  secret_name     = "HARBOR_PASS"
  plaintext_value = local.ci_password
}

# ai-scheduler: 現状 cd.yml が BWS 直読み (BWS_ACCESS_TOKEN 失効で CI 全滅)。
# 配布後に cd.yml を secrets.HARBOR_USER/secrets.HARBOR_PASS 参照へ変え、
# BWS_ACCESS_TOKEN 依存を外す PR を出す (broker 移行までのつなぎ)。
resource "github_actions_secret" "ai_scheduler_harbor_username" {
  repository      = "ai-scheduler"
  secret_name     = "HARBOR_USER"
  plaintext_value = local.ci_username
}

resource "github_actions_secret" "ai_scheduler_harbor_password" {
  repository      = "ai-scheduler"
  secret_name     = "HARBOR_PASS"
  plaintext_value = local.ci_password
}
