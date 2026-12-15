variable "ssh_user" {
  description = "worker ノードの SSH ユーザー名"
  type        = string
  default     = "kigawa"
}

variable "control_plane_ssh_key_bitwarden_id" {
  description = "worker ノードの SSH 秘密鍵(Bitwarden Secrets Manager の ID)"
  type        = string
  default     = "0393671f-6ef0-4650-be98-b364013f8644"
}

variable "sudo_password_bitwarden_id" {
  description = "worker ノードの sudo パスワード(Bitwarden Secrets Manager の ID)"
  type        = string
  default     = "52b44d60-7cab-429f-929a-b4340139b6d8"
}

variable "worker_hosts" {
  description = "earlyoom を入れる worker ノード(自宅 LAN のアドレス)"
  type        = map(string)
  default = {
    k8s-worker1 = "192.168.1.228"
    k8s-worker3 = "192.168.1.130"
    k8s-worker4 = "192.168.1.121"
    k8s-worker5 = "192.168.1.150"
  }
}
