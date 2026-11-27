variable "host" {
  description = "SSH の接続先(公開 IP)"
  type        = string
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

variable "fqdn" {
  description = "ノードの証明書の名前(例: bao-02.kigawa.net)。seal-status の接続先は 127.0.0.1 に固定し、名前だけこの FQDN で検証する"
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.fqdn))
    error_message = "fqdn は小文字の FQDN で指定する(例: bao-02.kigawa.net)。"
  }
}
