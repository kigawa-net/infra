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

variable "textfile_directory" {
  description = "node_exporter の textfile collector が読むディレクトリ。node-exporter モジュールの textfile_directory と揃える"
  type        = string
  default     = "/var/lib/node_exporter/textfile"
}
