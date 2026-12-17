output "cookie_secret_bws_id" {
  description = "application/latte-ai/oauth2-proxy.yaml の cookie-secret の値を、手動作成した対応 Secret に設定する(k8s の BitwardenSecret operator は廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)"
  value       = bitwarden-secrets_secret.cookie_secret.id
}

output "proxy_secret_bws_id" {
  description = "application/latte-ai/oauth2-proxy.yaml の proxy-secret の値を、手動作成した対応 Secret に設定する(k8s の BitwardenSecret operator は廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)"
  value       = bitwarden-secrets_secret.proxy_secret.id
}
