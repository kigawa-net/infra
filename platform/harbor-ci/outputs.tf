output "phase" {
  description = "現在のフェーズ (enable_harbor_robot=false → Phase 1 配布のみ、true → Phase 2 ロボット管理)"
  value       = var.enable_harbor_robot ? "phase2-robot" : "phase1-distribute"
}

output "ci_username" {
  description = "配布中の CI ユーザー名 (Phase 1 は既存 BWS 値、Phase 2 は robot$<name>)。値は state に残るため出力は non-sensitive にしない"
  value       = local.ci_username
  sensitive   = true
}
