terraform {
  required_version = ">= 1.6"

  backend "s3" {
    bucket = "infra"
    key    = "platform/openbao-config/terraform.tfstate"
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
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.0"
    }
  }
}

# 認証情報は環境変数から(VAULT_ADDR / VAULT_TOKEN)。コードにも state にも書かない。
# 適用は人間だけで、管理者が OIDC で取得した短命 token をその場で入れる
# (docs/openbao-phase2-auth-design.md §5)。CI は fmt / validate のみ。
provider "vault" {}
