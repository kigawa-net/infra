variable "host" {
  type = string
}

variable "ssh_user" {
  type = string
}

variable "ssh_private_key" {
  type      = string
  sensitive = true
}

variable "sudo_password" {
  type      = string
  sensitive = true
}

variable "exports" {
  description = "NFS export の一覧。/etc/exports 内の管理ブロックとして冪等に適用する"
  type = list(object({
    path    = string
    clients = string
    options = string
  }))

  validation {
    condition     = length(var.exports) > 0
    error_message = "exports は1件以上指定する。"
  }
}

variable "allow_cidr" {
  description = "NFS(TCP 2049)への接続を許可する CIDR (ufw が有効なときだけ適用)"
  type        = string
  default     = "192.168.1.0/24"
}

variable "ensure_docker_running" {
  description = "docker.service の unit が存在すれば enable --now する(ビルド用。未インストールなら何もしない)"
  type        = bool
  default     = true
}
