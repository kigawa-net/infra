# Phase 2: 既存 robot$forgejo-ci を Terraform 管理下に置く (import)。
#
# 経緯: Phase 1 は既存 BWS 値の配布のみだったが、BWS 値と Harbor 実体の不一致が
# 発覚したため、2026-12-10 に robot$forgejo-ci (id 16) の secret を Harbor API
# でローテし BWS/GitHub へ配布した。その後、このモジュールで同ロボットを
# import し、secret ローテーションと配布を IaC 化する。
# 既存コンシューマ (admin-panel の直書きユーザー名、ai-scheduler/velocity の
# secrets) は robot 名が変わらないため無変更でよい。
#
# import のため enable_harbor_robot=false には戻せない (戻す場合は先に
# import ブロックを削除すること)。

import {
  to = harbor_robot_account.ci_push[0]
  id = "/robots/16"
}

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

# --- Harbor システムロボット (管理対象: 既存 robot$forgejo-ci id=16) ---

resource "random_password" "ci_robot_secret" {
  count   = var.enable_harbor_robot ? 1 : 0
  length  = 32
  special = false
}

# 権限は現行 robot$forgejo-ci と同一にする (2026-12-10 Harbor API で確認):
# private / library / kigawa-net / latte-ai の各 project へ push+pull。
# 共有 CI ロボットのため削除保護する (誤って消すと全 CI が止まる)。
# ローテーションは random_password の置換で行う (traint 後に apply)。
resource "harbor_robot_account" "ci_push" {
  count       = var.enable_harbor_robot ? 1 : 0
  name        = var.robot_name
  description = "GitHub Actions CI push 用 (kigawa-net/infra platform/harbor-ci 管理)"
  level       = "system"
  duration    = -1 # 無期限 (ローテーションは random_password 置換で行う)

  secret = random_password.ci_robot_secret[0].result

  permissions {
    kind      = "project"
    namespace = "private"
    access {
      action   = "push"
      resource = "repository"
    }
    access {
      action   = "pull"
      resource = "repository"
    }
  }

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

  permissions {
    kind      = "project"
    namespace = "kigawa-net"
    access {
      action   = "push"
      resource = "repository"
    }
    access {
      action   = "pull"
      resource = "repository"
    }
  }

  permissions {
    kind      = "project"
    namespace = "latte-ai"
    access {
      action   = "push"
      resource = "repository"
    }
    access {
      action   = "pull"
      resource = "repository"
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

# ロボットのクレデンシャルを BWS に保存 (broker や将来の利用者が BWS 経由で
# 読めるようにする。platform/argocd-ci の velocity 配布は別 PR でこちらの
# ID を参照するように切替える)。
resource "bitwarden-secrets_secret" "ci_robot_user" {
  count      = var.enable_harbor_robot ? 1 : 0
  key        = "harbor-ci-user"
  value      = format("robot$%s", var.robot_name)
  project_id = var.bws_project_id
  note       = "Harbor CI ロボットのユーザー名 (kigawa-net/infra platform/harbor-ci 管理。2026-12-10 Phase 2 で robot$forgejo-ci を管理下に)"
}

resource "bitwarden-secrets_secret" "ci_robot_pass" {
  count      = var.enable_harbor_robot ? 1 : 0
  key        = "harbor-ci-pass"
  value      = random_password.ci_robot_secret[0].result
  project_id = var.bws_project_id
  note       = "Harbor CI ロボットのシークレット (kigawa-net/infra platform/harbor-ci 管理。ローテは random_password 置換＋apply)"
}

# --- GitHub Actions secrets への配布 ---
#
# admin-panel build-push.yml はユーザー名直書き (robot$forgejo-ci)＋
# secrets.HARBOR_PASS。ロボット名は不変のため workflow 変更は不要。
# ai-scheduler cd.yml は secrets.HARBOR_USER/HARBOR_PASS 参照 (PR #71)。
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

# ai-scheduler: cd.yml が secrets.HARBOR_USER/secrets.HARBOR_PASS を参照 (PR #71)。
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
