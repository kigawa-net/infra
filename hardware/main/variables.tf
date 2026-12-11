variable "host" {
  type    = string
  default = "192.168.1.242"
}

variable "ssh_user" {
  type    = string
  default = "kigawa"
}

variable "ssh_key_bitwarden_id" {
  description = "main に SSH できる秘密鍵の bws secret ID (k8s ワーカー群と同じ鍵)"
  type        = string
  default     = "0393671f-6ef0-4650-be98-b364013f8644"
}

variable "sudo_password_bitwarden_id" {
  description = "main の sudo パスワードの secret ID。main は自宅の開発ホストでクラスタ共通と異なるため専用 secret(infra-main-sudo-password)を使う(k8s-main と同じ)"
  type        = string
  default     = "f9100e2e-13e8-4925-805d-b51c002caa5b"
}
