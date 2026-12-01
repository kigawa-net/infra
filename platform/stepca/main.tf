# step-ca 用の Keycloak クライアント(realm: develop)。
#
# step-ca の OIDC provisioner がこのクライアントを使い、`step ssh login` の
# Authorization Code フロー(ブラウザ)で ID token を受け取る。redirect は step CLI が
# ローカルに立てる http://127.0.0.1:10000(step-ca provisioner の listenAddress)。
#
# client secret は ca.json に保存され /provisioners で公開される(ネイティブアプリの
# OAuth では secret は秘密ではない)。それでも K8s Secret 経由で渡す。
resource "keycloak_openid_client" "step_ca" {
  realm_id    = var.keycloak_realm
  client_id   = "step-ca"
  name        = "step-ca (SSH certificates)"
  description = "step-ca の OIDC provisioner。Keycloak の身元で SSH ユーザー証明書を発行する"
  enabled     = true
  access_type = "CONFIDENTIAL"

  standard_flow_enabled        = true
  # ブラウザを開けない環境用(RFC 8628)。`step ssh login --console` が使う。
  oauth2_device_authorization_grant_enabled = true
  implicit_flow_enabled        = false
  direct_access_grants_enabled = false
  service_accounts_enabled     = false

  # step CLI のローカルコールバック。step-ca の provisioner listenAddress と一致させる。
  valid_redirect_uris = ["http://127.0.0.1:10000"]

  # step は PKCE も送れるが、confidential client + client secret で動くため必須にしない。
  # MFA は realm の authentication flow で強制する(このクライアントでは制御しない)。
}
