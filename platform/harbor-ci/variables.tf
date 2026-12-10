# Harbor CI ロボット + GitHub Actions secrets の IaC 管理。
#
# 移行方針 (hardware/cloudflare/tokens.tf と同じ 2 段階):
#   Phase 1 (enable_harbor_robot = false, 既定):
#     既存 Harbor クレデンシャル (BWS: harbor-user/harbor-pass) を
#     GitHub Actions secret として配布するだけ。Harbor 側は何も作らない。
#     利用側 (admin-panel build-push, ai-scheduler cd) は古い取得経路
#     (GitHub secret 直書き / BWS 直読み) のまま動き続けるので無停止。
#   Phase 2 (enable_harbor_robot = true):
#     harbor_robot_account を Terraform で作成し、生成シークレットを
#     BWS に保存、その値を GitHub secret に配布する。別 PR で利用側を
#     切替 (BWS 直読みをやめ secrets.HARBOR_* を使う)。切替後に古い
#     robot$forgejo-ci を Harbor ダッシュボードで無効化・削除する。
#
# 前提:
#   - Harbor admin パスワードは prod harbor-helm-core Secret 由来。
#     初回は kubectl --context prod -n harbor get secret harbor-helm-core
#     -o jsonpath='{.data.HARBOR_ADMIN_PASSWORD}' | base64 -d で取得し、
#     BWS に登録、その secret ID を TF_VAR_harbor_admin_password 経由で
#     注入する (platform/run.sh が bws_get_value で行う。Phase 1 では
#     harbor provider を使わないので空でも plan 可能)。
#   - GitHub App (app_id 4316503, kigawa-net org installation 147092408) に
#     "Secrets" (organization: write ではなく repository: Administration
#     write + Secrets write) が必要。platform/github と同じ鍵を再利用する。

variable "harbor_url" {
  description = "Harbor のベース URL (provider 用)"
  type        = string
  default     = "https://harbor.kigawa.net"
}

variable "harbor_admin_username" {
  description = "Harbor 管理者ユーザー名 (既定 admin)。Phase 1 では未使用"
  type        = string
  default     = "admin"
}

variable "harbor_admin_password" {
  description = "Harbor 管理者パスワード。platform/run.sh が BWS secret harbor-admin-password (3cb785fd-5c8f-4d0a-aad8-b51c012bc683) から TF_VAR_harbor_admin_password として注入する"
  type        = string
  sensitive   = true
  default     = ""
}

variable "enable_harbor_robot" {
  description = "true のとき harbor_robot_account を管理する (既存 robot$forgejo-ci id=16 を import 済み)。false に戻す場合は先に main.tf の import ブロックを削除すること"
  type        = bool
  default     = true
}

variable "robot_name" {
  description = "管理対象のシステムロボット名。既存 robot$forgejo-ci (Harbor id 16) をそのまま管理下に置くため forgejo-ci。Harbor 上のフル名は robot$forgejo-ci"
  type        = string
  default     = "forgejo-ci"
}

variable "bws_organization_id" {
  description = "Bitwarden Secrets Manager organization ID (k8s BitwardenSecret CRD と同じ)"
  type        = string
  default     = "a2b57f3d-6e2b-4467-b499-b31e00bfd804"
}

variable "bws_project_id" {
  description = "生成シークレットの保存先 Bitwarden project ID (platform/argocd-ci と同じ github-app-kigawa-net 系プロジェクト)"
  type        = string
  default     = "3f39dcb2-4e04-4c80-bcc4-b3e100e4e27a"
}

variable "existing_harbor_user_bws_id" {
  description = "既存 Harbor CI ユーザー名の BWS secret ID (Phase 1 配布元。platform/argocd-ci と同じ harbor-user)"
  type        = string
  default     = "929d361e-e599-4b58-b173-b3e201004d0a"
}

variable "existing_harbor_pass_bws_id" {
  description = "既存 Harbor CI パスワードの BWS secret ID (Phase 1 配布元。platform/argocd-ci と同じ harbor-pass)"
  type        = string
  default     = "13c66d3b-7eb6-4c37-b466-b3e2010057b1"
}

variable "github_app_id" {
  description = "kigawa-net GitHub App の App ID (platform/github と同じ)"
  type        = string
  default     = "4316503"
}

variable "github_app_installation_id" {
  description = "kigawa-net org への GitHub App installation ID (platform/github と同じ 147092408)"
  type        = string
  default     = "147092408"
}

variable "github_app_private_key" {
  description = "kigawa-net GitHub App の秘密鍵。platform/run.sh が BWS secret 97b6eba7-... から TF_VAR_github_app_private_key として注入する"
  type        = string
  sensitive   = true
}
