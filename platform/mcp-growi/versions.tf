# 注意(2026-12-17): このモジュールは CI が適用しない(terraform-v2.yml の
# PLATFORM_MANUAL_MODULES)。R2 バックエンド(platform/mcp-growi/terraform.tfstate)の
# state は空で、実リソース(Keycloak client "mcp-growi"、BWS 項目
# mcp-growi-keycloak-{client-secret,cookie-secret})は手動運用のものが実在する。
# 再開するときは人間が次を行ってから apply する:
#   1. terraform init (R2 認証情報は platform/run.sh と同じ手順)
#   2. import: keycloak_openid_client.mcp_growi(= "mcp-growi" の client UUID)、
#      bitwarden-secrets_secret.client_secret / cookie_secret(= BWS 項目の ID)
#   3. plan が destroy/create を含まないことを確認してから apply
terraform {
  required_version = ">= 1.6"

  backend "s3" {
    bucket = "infra"
    key    = "platform/mcp-growi/terraform.tfstate"
    region = "auto"
    endpoints = {
      s3 = "https://e9f30fd43ef4cc3d46050e34dad5c811.r2.cloudflarestorage.com"
    }
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    use_path_style              = true
  }

  required_providers {
    keycloak = {
      source  = "mrparkers/keycloak"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
    bitwarden-secrets = {
      source  = "bitwarden/bitwarden-secrets"
      version = "~> 1.0"
    }
  }
}

provider "bitwarden-secrets" {
  api_url         = "https://api.bitwarden.com"
  identity_url    = "https://identity.bitwarden.com"
  organization_id = var.bws_organization_id
}

provider "keycloak" {
  client_id = "admin-cli"
  username  = "admin"
  password  = var.keycloak_admin_password
  url       = var.keycloak_url
  realm     = "master"
}
