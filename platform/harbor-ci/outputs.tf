output "phase" {
  description = "現在のフェーズ (enable_harbor_robot=false → Phase 1 配布のみ、true → ロボット管理)"
  value       = var.enable_harbor_robot ? "robot-managed" : "phase1-distribute"
}

output "robot_full_name" {
  description = "管理中のロボットの Harbor 上のフル名"
  value       = format("robot$%s", var.robot_name)
}

output "bws_ci_user_secret_id" {
  description = "ロボットユーザー名 BWS エントリ ID (platform/argocd-ci の velocity 配布の切替先)"
  value       = var.enable_harbor_robot ? bitwarden-secrets_secret.ci_robot_user[0].id : null
}

output "bws_ci_pass_secret_id" {
  description = "ロボットシークレット BWS エントリ ID (platform/argocd-ci の velocity 配布の切替先)"
  value       = var.enable_harbor_robot ? bitwarden-secrets_secret.ci_robot_pass[0].id : null
}

output "ci_username" {
  description = "配布中の CI ユーザー名 (Phase 1 は既存 BWS 値、Phase 2 は robot$<name>)。値は state に残るため出力は non-sensitive にしない"
  value       = local.ci_username
  sensitive   = true
}
