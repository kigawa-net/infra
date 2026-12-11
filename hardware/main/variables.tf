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
  description = "main の sudo パスワードの bws secret ID (k8s ワーカー群と同じ)"
  type        = string
  default     = "52b44d60-7cab-429f-929a-b4340139b6d8"
}
