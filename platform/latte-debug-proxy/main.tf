# latte-dev.kigawa.net の oauth2-proxy 用パブリッククライアント(PKCE)。
# ログインを許可するユーザーは、oauth2-proxy 側(application/latte-ai/oauth2-proxy.yaml)で絞る。
resource "keycloak_openid_client" "latte_debug_proxy" {
  realm_id  = var.keycloak_realm
  client_id = "latte-debug-proxy"
  name      = "Latte Debug UI (latte-dev.kigawa.net)"
  enabled   = true

  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = false
  pkce_code_challenge_method   = "S256"

  valid_redirect_uris = ["${var.latte_origin}/debug/oauth2/callback"]
  web_origins         = [var.latte_origin]
}

# oauth2-proxy の Cookie 暗号化キー(32 文字)。対応する k8s Secret は手動作成する(operator 廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)。
resource "random_password" "cookie_secret" {
  length  = 32
  special = false
}

resource "bitwarden-secrets_secret" "cookie_secret" {
  key        = "latte-debug-proxy-cookie-secret"
  value      = random_password.cookie_secret.result
  project_id = var.bws_project_id
}

# Latte Debug UI へのリクエストに付与する共有シークレット(32 文字)。対応する k8s Secret は手動作成する(operator 廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)。
resource "random_password" "proxy_secret" {
  length  = 32
  special = false
}

resource "bitwarden-secrets_secret" "proxy_secret" {
  key        = "latte-debug-proxy-proxy-secret"
  value      = random_password.proxy_secret.result
  project_id = var.bws_project_id
}
