output "client_secret_bws_id" {
  description = "BWS secret ID for client-secret。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 mcp-server-bws.yaml。kigawa-net-k8s docs/sm-operator-removal.md 参照)"
  value       = bitwarden-secrets_secret.client_secret.id
}

output "cookie_secret_bws_id" {
  description = "BWS secret ID for cookie-secret。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 mcp-server-bws.yaml。kigawa-net-k8s docs/sm-operator-removal.md 参照)"
  value       = bitwarden-secrets_secret.cookie_secret.id
}
