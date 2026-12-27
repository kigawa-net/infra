output "develop_client_secret_bws_id" {
  description = "BWS secret ID for fomage's develop-realm (dev/stg) client secret。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 kigawa-net-k8s の fomage-keycloak BitwardenSecret。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: in kigawa-net-k8s's fomage-keycloak BitwardenSecret for fonsole/dev and fonsole/stg"
  value       = bitwarden-secrets_secret.fomage_develop_client_secret.id
}

output "manage_client_secret_bws_id" {
  description = "BWS secret ID for fomage's manage-realm (prod) client secret。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 kigawa-net-k8s の fomage-keycloak BitwardenSecret。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: in kigawa-net-k8s's fomage-keycloak BitwardenSecret for fonsole/prod"
  value       = bitwarden-secrets_secret.fomage_manage_client_secret.id
}
