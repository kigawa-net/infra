output "issuer" {
  description = "OIDC issuer(oauth2-proxy の oidc_issuer_url と一致させる)"
  value       = "${var.keycloak_url}/realms/${var.keycloak_realm}"
}

output "client_id" {
  description = "ネイティブアプリが使う公開クライアントの client_id"
  value       = keycloak_openid_client.velink_desktop.client_id
}

output "audience" {
  description = "access token の aud に入る値(oauth2-proxy の extraAudiences)"
  value       = keycloak_openid_client.velink_resource.client_id
}

output "device_authorization_endpoint" {
  value = "${var.keycloak_url}/realms/${var.keycloak_realm}/protocol/openid-connect/auth/device"
}

output "token_endpoint" {
  value = "${var.keycloak_url}/realms/${var.keycloak_realm}/protocol/openid-connect/token"
}
