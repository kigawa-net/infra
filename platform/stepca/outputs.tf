output "client_id" {
  description = "step-ca の OIDC client_id"
  value       = keycloak_openid_client.step_ca.client_id
}

output "client_secret" {
  description = "step-ca の OIDC client secret(K8s Secret step-ca-secrets に入れる)"
  value       = keycloak_openid_client.step_ca.client_secret
  sensitive   = true
}

output "issuer" {
  description = "OIDC issuer"
  value       = "${var.keycloak_url}/realms/${var.keycloak_realm}"
}

output "discovery_url" {
  description = "step-ca の provisioner に渡す OpenID Connect Discovery URL"
  value       = "${var.keycloak_url}/realms/${var.keycloak_realm}/.well-known/openid-configuration"
}
