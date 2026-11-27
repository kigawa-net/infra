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

variable "units" {
  description = "needrestart の自動再起動から除外する systemd unit 名の一覧。"
  type        = list(string)
  nullable    = false

  validation {
    condition     = length(var.units) > 0 && alltrue([for unit in var.units : can(regex("^[a-zA-Z0-9@._-]+$", unit))])
    error_message = "units は 1 件以上指定し、各 unit 名には英数字と @ . _ - のみを使ってください。"
  }
}
