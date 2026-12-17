output "token_bws_id" {
  description = "BWS secret ID for the ArgoCD API token。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)"
  value       = bitwarden-secrets_secret.rpgcore_pr_ci_token.id
}

output "kigawa_net_k8s_ci_dryrun_token_bws_id" {
  description = "BWS secret ID for the kigawa-net-k8s CI dry-run ServiceAccount token — consumed by platform/github to populate the CI_DRYRUN_SA_TOKEN Actions secret"
  value       = bitwarden-secrets_secret.kigawa_net_k8s_ci_dryrun_token.id
}
