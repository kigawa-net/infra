variable "host" {
  description = "ノードの IP(SSH の接続先)"
  type        = string
}

variable "ssh_user" {
  description = "SSH ユーザ。この module は sudo パスワードを使わないので root を前提にする"
  type        = string
  default     = "root"
}

variable "ssh_private_key" {
  description = "SSH 秘密鍵"
  type        = string
  sensitive   = true
}

variable "tunnel_id" {
  description = "Cloudflare Tunnel の ID(hardware/cloudflare の state から取る)"
  type        = string
}

variable "tunnel_secret" {
  description = "Tunnel の secret(base64)。credentials JSON に入る"
  type        = string
  sensitive   = true
}

variable "account_id" {
  description = "Cloudflare アカウント ID(credentials JSON の AccountTag)"
  type        = string
}

variable "hostname" {
  description = "公開ホスト名(例: bao.kigawa.net)。Access の後ろに置く"
  type        = string
}

variable "fqdn" {
  description = "ノード自身の FQDN。originServerName に使い、裏側 TLS の名前検証を証明書の SAN と一致させる"
  type        = string
}

variable "origin" {
  description = "tunnel の裏側。各ノードの loopback の OpenBao(設計 §1)"
  type        = string
  default     = "https://127.0.0.1:8200"
}

variable "cloudflared_version" {
  description = "cloudflared のリリースタグ。GitHub releases のものだけを使う(#190)"
  type        = string
  default     = "2026.12.0"

  validation {
    condition     = can(regex("^[0-9]{4}\\.[0-9]{1,2}\\.[0-9]{1,2}$", var.cloudflared_version))
    error_message = "cloudflared_version は 2026.12.0 の形のリリースタグ。"
  }
}

variable "cloudflared_sha256" {
  description = "cloudflared-linux-amd64 の SHA256(リリースの checksum と突き合わせてから入れる)"
  type        = string
  default     = "55a73f40dfac9bee4a3bde83d8e8ff9364ba35816c4921adca949dc4fb9ba3ef"

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.cloudflared_sha256))
    error_message = "cloudflared_sha256 は16進64桁。"
  }
}
