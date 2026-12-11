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

variable "packages" {
  description = "導入する docker 関連パッケージ (Ubuntu リポジトリの docker.io 系)"
  type        = list(string)
  default     = ["docker.io"]
}
