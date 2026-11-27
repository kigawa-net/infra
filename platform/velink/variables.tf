variable "keycloak_url" {
  description = "Keycloak base URL"
  type        = string
  default     = "https://user.kigawa.net"
}

variable "keycloak_realm" {
  description = "Keycloak realm ID"
  type        = string
  default     = "develop"
}

variable "keycloak_admin_password" {
  description = "Keycloak admin password (injected by run.sh from BWS)"
  type        = string
  sensitive   = true
}

variable "velink_origin" {
  description = "velink の公開オリジン(oauth2-proxy の前段)"
  type        = string
  default     = "https://velink.kigawa.net"
}
