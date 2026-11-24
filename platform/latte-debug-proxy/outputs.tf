output "cookie_secret_bws_id" {
  description = "application/latte-ai/oauth2-proxy.yaml の cookie-secret の bwSecretId に設定する"
  value       = bitwarden-secrets_secret.cookie_secret.id
}

output "proxy_secret_bws_id" {
  description = "application/latte-ai/oauth2-proxy.yaml の proxy-secret の bwSecretId に設定する"
  value       = bitwarden-secrets_secret.proxy_secret.id
}
