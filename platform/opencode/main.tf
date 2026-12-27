# opencode.kigawa.net の oauth2-proxy 用パブリッククライアント(PKCE)。
# ログインを許可するユーザーは、oauth2-proxy 側(kigawa-net-k8s の opencode/oauth2-proxy-configmap.yaml)で絞る。
resource "keycloak_openid_client" "opencode" {
  realm_id  = var.keycloak_realm
  client_id = "opencode"
  name      = "OpenCode (opencode.kigawa.net)"
  enabled   = true

  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = false
  pkce_code_challenge_method   = "S256"

  valid_redirect_uris = ["${var.opencode_origin}/oauth2/callback"]
  web_origins         = [var.opencode_origin]
}

# baton.kigawa.net (Baton) のパブリッククライアント(PKCE)。
# - /oauth2/callback: 移行期間中の oauth2-proxy 用（切り替え後に外す）
# - /auth/callback:   Baton 自身の OIDC ログイン用（v0.10.237 以降）
# パブリッククライアントなので client_secret は持たない。Baton 自身のログインでは
# cookie 署名用の cookie_secret が必須のため、下の BWS シークレットを使う。
resource "keycloak_openid_client" "baton" {
  realm_id  = var.keycloak_realm
  client_id = "baton"
  name      = "Baton (baton.kigawa.net)"
  enabled   = true

  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = false
  pkce_code_challenge_method   = "S256"

  valid_redirect_uris = [
    "${var.baton_origin}/oauth2/callback",
    "${var.baton_origin}/auth/callback",
  ]
  web_origins = [var.baton_origin]
}

# baton.kigawa.net のリモートMCP（POST /mcp）用パブリッククライアント(PKCE)。
# OpenCode など MCP クライアントが OAuth 認可コードフローでトークンを受け取り、
# Authorization: Bearer で Baton に送る（v0.10.415）。コールバックはクライアント側の
# ループバック (127.0.0.1:19516)。Baton は Bearer の JWT を realm の JWKS で検証し、
# email の許可リスト（baton.json の oidc.allowed_emails）をブラウザログインと同じ基準で効かせる。
resource "keycloak_openid_client" "baton_mcp" {
  realm_id  = var.keycloak_realm
  client_id = "baton-mcp"
  name      = "Baton MCP (baton.kigawa.net)"
  enabled   = true

  access_type                  = "PUBLIC"
  standard_flow_enabled        = true
  direct_access_grants_enabled = false
  pkce_code_challenge_method   = "S256"

  valid_redirect_uris = ["http://127.0.0.1:19516/callback"]
  web_origins         = ["http://127.0.0.1:19516"]
}

# Keycloak のアクセストークンは aud に自分の client を含まないことが多いため、
# aud にブラウザ用クライアント「baton」を入れる。Baton 側の audience 検証
# （oidc_verify_access_token → oidc.client_id in aud）を baton.json の変更なしで通す。
# id_token は汚さない（MCP クライアント自身の audience 検証を単純に保つ）。
resource "keycloak_openid_audience_protocol_mapper" "baton_mcp_audience" {
  realm_id                 = var.keycloak_realm
  client_id                = keycloak_openid_client.baton_mcp.id
  name                     = "baton-audience"
  included_client_audience = "baton"
  add_to_id_token          = false
  add_to_access_token      = true
}

# Baton 自身の OIDC ログインで使うセッションクッキーの署名鍵。
# main ホストの ~/.config/baton/baton.json の oidc.cookie_secret に設定する。
resource "random_password" "baton_cookie_secret" {
  length  = 48
  special = false
}

resource "bitwarden-secrets_secret" "baton_cookie_secret" {
  key        = "baton-oidc-cookie-secret"
  value      = random_password.baton_cookie_secret.result
  project_id = var.bws_project_id
}

# oauth2-proxy の Cookie 暗号化キー(32 文字)。対応する k8s Secret は手動作成する(operator 廃止済み。kigawa-net-k8s docs/sm-operator-removal.md 参照)。
resource "random_password" "cookie_secret" {
  length  = 32
  special = false
}

resource "bitwarden-secrets_secret" "cookie_secret" {
  key        = "opencode-oauth2-proxy-cookie-secret"
  value      = random_password.cookie_secret.result
  project_id = var.bws_project_id
}
