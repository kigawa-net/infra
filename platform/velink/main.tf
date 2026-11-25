# velink 用の Keycloak クライアント(realm: develop)。
#
# velink は oauth2-proxy(Bearer 専用)の背後にあり、Keycloak の JWT を検証する。
# oauth2-proxy は aud に "velink" を含むトークンだけを受け付ける
# (alpha config の extraAudiences: [velink])。

# aud 用のクライアント。トークンを受け取る側(リソースサーバー)を表すだけで、
# ログインには使わない。
resource "keycloak_openid_client" "velink_resource" {
  realm_id    = var.keycloak_realm
  client_id   = "velink"
  name        = "velink resource server"
  enabled     = true
  access_type = "BEARER-ONLY"
}

# ネイティブアプリ用の公開クライアント。client_secret は持たない。
# Device Authorization Grant(RFC 8628)だけを許可する。
resource "keycloak_openid_client" "velink_desktop" {
  realm_id    = var.keycloak_realm
  client_id   = "velink-desktop"
  name        = "velink desktop"
  enabled     = true
  access_type = "PUBLIC"

  standard_flow_enabled        = false
  implicit_flow_enabled        = false
  direct_access_grants_enabled = false
  service_accounts_enabled     = false

  oauth2_device_authorization_grant_enabled = true

  # refresh token を使い回さず、ローテーションする(既定どおり)。
  use_refresh_tokens = true

  # offline_access で取得した refresh token がロール絞り込みの影響を受けないよう、
  # full scope は既定(true)のままにする。
  full_scope_allowed = true
}

# aud に velink を載せる client scope。
resource "keycloak_openid_client_scope" "velink_audience" {
  realm_id    = var.keycloak_realm
  name        = "velink-audience"
  description = "aud に velink を含める(velink の oauth2-proxy 用)"
}

resource "keycloak_openid_audience_protocol_mapper" "velink_audience" {
  realm_id                 = var.keycloak_realm
  name                     = "velink audience"
  client_scope_id          = keycloak_openid_client_scope.velink_audience.id
  included_client_audience = keycloak_openid_client.velink_resource.client_id
  add_to_id_token          = false
  add_to_access_token      = true
}

# default scope に velink-audience を足す。offline_access は optional にして、
# クライアントが scope=openid offline_access を要求したときだけ refresh token を
# オフライン用にする。
resource "keycloak_openid_client_default_scopes" "velink_desktop" {
  realm_id  = var.keycloak_realm
  client_id = keycloak_openid_client.velink_desktop.id

  default_scopes = [
    "profile",
    "email",
    "roles",
    "web-origins",
    keycloak_openid_client_scope.velink_audience.name,
  ]
}

resource "keycloak_openid_client_optional_scopes" "velink_desktop" {
  realm_id  = var.keycloak_realm
  client_id = keycloak_openid_client.velink_desktop.id

  optional_scopes = ["offline_access"]
}
