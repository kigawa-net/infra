# mivra (kigawa-net/mivra) の Keycloak クライアント。realm は kigawa-net を共用する。
#
# mivra の web / admin Worker は authorization code + PKCE でログインし、
# wrangler.toml に KEYCLOAK_CLIENT_SECRET を設定していない(packages/auth も
# secret 無しで token exchange できる)ため、どちらも public クライアントにする。
#
# redirect URI は Keycloak 側で完全一致になるので、/auth/callback だけを登録する。
# 本番ドメインは mivra.kigawa.net を想定(mivra 側の wrangler routes は未設定)。
# staging 用のホストが決まったら、ここに追加する。

resource "keycloak_openid_client" "mivra_web" {
  realm_id  = var.keycloak_realm
  client_id = "mivra-web"
  name      = "mivra web"
  enabled   = true

  access_type = "PUBLIC"

  standard_flow_enabled        = true
  implicit_flow_enabled        = false
  direct_access_grants_enabled = false
  service_accounts_enabled     = false

  pkce_code_challenge_method = "S256"

  valid_redirect_uris = [
    "http://localhost:8787/auth/callback",
    "http://127.0.0.1:8787/auth/callback",
    "https://mivra.kigawa.net/auth/callback",
  ]

  web_origins = [
    "http://localhost:8787",
    "https://mivra.kigawa.net",
  ]
}

resource "keycloak_openid_client" "mivra_admin" {
  realm_id  = var.keycloak_realm
  client_id = "mivra-admin"
  name      = "mivra admin"
  enabled   = true

  access_type = "PUBLIC"

  standard_flow_enabled        = true
  implicit_flow_enabled        = false
  direct_access_grants_enabled = false
  service_accounts_enabled     = false

  pkce_code_challenge_method = "S256"

  # admin Worker を別ホストに置く場合は、そのホストの /auth/callback を追加する。
  valid_redirect_uris = [
    "http://localhost:8787/auth/callback",
    "http://127.0.0.1:8787/auth/callback",
    "https://mivra.kigawa.net/auth/callback",
  ]

  web_origins = [
    "http://localhost:8787",
    "https://mivra.kigawa.net",
  ]
}
