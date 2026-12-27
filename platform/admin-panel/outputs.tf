output "ci_token_bws_id" {
  description = "BWS secret ID for ci-token。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 admin-panel k8s/base/。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: admin-panel's k8s/base/github-app-bws.yaml"
  value       = bitwarden-secrets_secret.ci_token.id
}

output "mariadb_root_password_bws_id" {
  description = "BWS secret ID for the MariaDB root password。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 admin-panel k8s/base/。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: admin-panel's k8s/base/admin-panel-db-bws.yaml"
  value       = bitwarden-secrets_secret.mariadb_root_password.id
}

output "mariadb_app_password_bws_id" {
  description = "BWS secret ID for the MariaDB app-user password。クラスタの Secret は手動作成して設定する(k8s の BitwardenSecret operator 廃止済み、旧 admin-panel k8s/base/。kigawa-net-k8s docs/sm-operator-removal.md 参照) 旧記載対象: admin-panel's k8s/base/admin-panel-db-bws.yaml"
  value       = bitwarden-secrets_secret.mariadb_app_password.id
}
