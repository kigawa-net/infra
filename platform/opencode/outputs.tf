output "cookie_secret_bws_id" {
  description = "kigawa-net-k8s の opencode/oauth2-proxy-bws.yaml の bwSecretId に設定する"
  value       = bitwarden-secrets_secret.cookie_secret.id
}

output "baton_oidc_cookie_secret_bws_id" {
  description = "main ホストの ~/.config/baton/baton.json の oidc.cookie_secret に入れる BWS シークレット(baton-oidc-cookie-secret)の ID"
  value       = bitwarden-secrets_secret.baton_cookie_secret.id
}
