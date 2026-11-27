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

variable "upgrade_time_utc" {
  description = "apt-daily-upgrade.timer の日次実行時刻(UTC)"
  type        = string

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.upgrade_time_utc))
    error_message = "upgrade_time_utc は 24 時間制の HH:MM で指定する(例: 03:00)。"
  }
}

variable "randomized_delay" {
  description = "RandomizedDelaySec に渡す最大遅延"
  type        = string
  default     = "30m"

  validation {
    condition     = can(regex("^[0-9]+(s|min|m|h)$", var.randomized_delay))
    error_message = "randomized_delay は数字と単位(s/min/m/h)で指定する(例: 30m)。"
  }
}
