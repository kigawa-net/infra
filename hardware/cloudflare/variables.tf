variable "api_token_bitwarden_id" {
  description = "Cloudflare APIトークンのBitwarden ID (Zone:DNS:Edit, Zone:Zone:Read 権限。Cloudflare Access を管理する場合は Account: Access: Apps and Policies = Edit も必要)"
  type        = string
  default     = "2ca12501-85e3-4b5b-a4e7-b4a201031365"
}

variable "zone_id" {
  description = "kigawa.net の Cloudflare Zone ID"
  type        = string
  default     = "ac52b110a9b655a56a9738d95bc28591"
}

variable "account_id" {
  description = "Cloudflare アカウントID（R2バケット等アカウントスコープのリソース管理に使用）"
  type        = string
  default     = "e9f30fd43ef4cc3d46050e34dad5c811"
}

variable "bao_02_public_ip" {
  description = "bao-02 の公開 IP。DNS-01 トークン (dns01_tokens.tf) の Client IP Filtering 用 (hardware/bao-02 の host と一致させる)"
  type        = string
  default     = "207.231.111.196"
}

variable "bao_03_public_ip" {
  description = "bao-03 の公開 IP。DNS-01 トークン (dns01_tokens.tf) の Client IP Filtering 用 (hardware/bao-03 の host と一致させる)"
  type        = string
  default     = "143.203.220.195"
}

variable "bao_02_public_ipv6" {
  description = "bao-02 の公開 IPv6。certbot が IPv6 で Cloudflare に出るため、トークンの IP 制限に v4 と併せて入れる (ip -6 addr の scope global)"
  type        = string
  default     = "2606:cc0:200:4d6::1"
}

variable "bao_03_public_ipv6" {
  description = "bao-03 の公開 IPv6。bao_02_public_ipv6 と同じ理由で v4 と併せて入れる"
  type        = string
  default     = "2a0f:6280:15::1:16f"
}

variable "openbao_hostname" {
  description = "OpenBao の入口のホスト名。Access アプリの domain と、後の DNS CNAME に使う(#469 Phase 2)"
  type        = string
  default     = "bao.kigawa.net"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.openbao_hostname))
    error_message = "openbao_hostname は小文字の FQDN にしてください。"
  }
}

variable "openbao_edge_api_token_bitwarden_id" {
  description = "Tunnel / Access 用トークン(openbao-edge-terraform)の BWS の ID。空のときは openbao_edge の provider と Tunnel / Access のリソースを飛ばす。ID の付け替えは scripts/openbao-edge-token-sync.sh が使う"
  type        = string
  # 2026-12-07 に scripts/openbao-edge-token-sync.sh が BWS に作った secret の ID。
  # 値のローテーションも同じスクリプト(update の場合)で行う。
  default = "5e65be41-a6bb-423a-a4ef-b5190079325c"
}

variable "r2_tokens" {
  description = "Terraform が発行する R2 API トークン (S3 資格情報) の定義。key=用途名、bucket=R2 バケット名"
  type = map(object({
    bucket = string
  }))
  default = {
    # 全 Terraform モジュールの state が入るバケット (hardware/run.sh, platform/run.sh が使う)
    terraform_state = { bucket = "infra" }
    # etcd の定期スナップショット用 (hardware/modules/etcd-backup)
    etcd_backup = { bucket = "etcd-backup" }
    # Fortis KV の日次ダンプのオフサイトコピー用 (kigawa-net-k8s fortis/fortis-backup-cronjob)
    fortis_backup = { bucket = "fortis-backup" }
  }
}

variable "access_admin_domains" {
  description = "Cloudflare Access で保護する tsuchitsunagu-admin のホスト (環境名 => ホスト名)"
  type        = map(string)
  default = {
    prod    = "tsuchitsunagu-admin.kigawa-e9f.workers.dev"
    dev     = "tsuchitsunagu-admin-dev.kigawa-e9f.workers.dev"
    staging = "tsuchitsunagu-admin-staging.kigawa-e9f.workers.dev"
  }
}

variable "access_manage_staging" {
  description = "staging も Terraform で管理するか。既存の Access があるため既定は true (import 済み)"
  type        = bool
  default     = true
}

variable "access_allowed_emails" {
  description = "Access で許可するメールアドレス。allowed_emails と allowed_email_domains が両方空なら Access リソースは作らない"
  type        = list(string)
  default     = ["kigawa01@outlook.jp", "account@kigawa.net"]
}

variable "access_allowed_email_domains" {
  description = "Access で許可するメールドメイン (例: example.com)"
  type        = list(string)
  default     = []
}

variable "access_session_duration" {
  description = "Access のセッション有効期間"
  type        = string
  default     = "24h"
}

variable "access_allowed_idps" {
  description = "許可する IdP の ID。空なら全 IdP を許可"
  type        = list(string)
  default     = ["bfa32e3c-a5d5-4f7c-9add-2a0713060ae4"]
}

variable "access_auto_redirect_to_identity" {
  description = "ログイン画面を経由せず IdP へ自動リダイレクトするか"
  type        = bool
  default     = false
}
