# mivra (kigawa-net/mivra) の Keycloak クライアント。realm は kigawa-net を共用する。
#
# mivra の web / admin Worker は authorization code + PKCE でログインし、
# wrangler.toml に KEYCLOAK_CLIENT_SECRET を設定していない(packages/auth も
# secret 無しで token exchange できる)ため、どちらも public クライアントにする。
#
# redirect URI は Keycloak 側で完全一致になるので、/auth/callback だけを登録する。
# 本番/staging は custom domain (mivra.kigawa.net / mivra-admin.kigawa.net と
# それぞれの -staging)で配信し、cdn の workers.dev もフォールバックとして残す。
# admin は 3 階層 (admin.mivra.kigawa.net) にすると *.kigawa.net のワイルドカード
# 証明書が効かず TLS が失敗するため、2 階層の mivra-admin.kigawa.net にしている。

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
    "https://mivra-staging.kigawa.net/auth/callback",
    "https://mivra-web-production.kigawa-e9f.workers.dev/auth/callback",
    "https://mivra-web-staging.kigawa-e9f.workers.dev/auth/callback",
  ]

  web_origins = [
    "http://localhost:8787",
    "https://mivra.kigawa.net",
    "https://mivra-staging.kigawa.net",
    "https://mivra-web-production.kigawa-e9f.workers.dev",
    "https://mivra-web-staging.kigawa-e9f.workers.dev",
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

  valid_redirect_uris = [
    "http://localhost:8787/auth/callback",
    "http://127.0.0.1:8787/auth/callback",
    "https://mivra-admin.kigawa.net/auth/callback",
    "https://mivra-admin-staging.kigawa.net/auth/callback",
    "https://mivra-admin-production.kigawa-e9f.workers.dev/auth/callback",
    "https://mivra-admin-staging.kigawa-e9f.workers.dev/auth/callback",
  ]

  web_origins = [
    "http://localhost:8787",
    "https://mivra-admin.kigawa.net",
    "https://mivra-admin-staging.kigawa.net",
    "https://mivra-admin-production.kigawa-e9f.workers.dev",
    "https://mivra-admin-staging.kigawa-e9f.workers.dev",
  ]
}
