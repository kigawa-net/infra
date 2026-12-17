output "org_service_client_secret_bws_id" {
  description = "BWS secret ID for kalender-org-service client-secret。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 k8s-system/keycloak/。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: k8s-system/keycloak/kalender-org-service-keycloak-bws.yaml"
  value       = bitwarden-secrets_secret.kalender_org_service_client_secret.id
}
