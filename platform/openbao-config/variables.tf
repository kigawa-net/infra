variable "jwt_audience" {
  description = "GitHub Actions の ID token の audience(設計 §2)"
  type        = string
  default     = "bao.kigawa.net"
}

variable "jwt_auth_path" {
  description = "JWT auth backend のマウントパス"
  type        = string
  default     = "jwt-github"
}

variable "ci_roles" {
  description = <<-EOT
    CI 用の Role。key が Role 名(例: recl-main。Vault の policy 名にも使うので
    英数字と - _ だけ)。repository / ref は GitHub OIDC の claim の値そのもの
    (ref は refs/heads/main の形)。KV のパスは repository の最後の要素と
    ref の最後の要素から作る(kv/data/ci/<repo>/<ref>)。
    異なる org に同名リポジトリがありパスが衝突する場合だけ kv_repo で
    <repo> 部分を上書きできる(既定は repository の最後の要素)。
  EOT
  type = map(object({
    repository = string
    ref        = string
    kv_repo    = optional(string)
  }))

  validation {
    condition     = alltrue([for name, r in var.ci_roles : can(regex("^[A-Za-z0-9_-]+$", name))])
    error_message = "Role 名は英数字と - _ だけにしてください(policy 名に使える文字)。"
  }
  validation {
    condition     = alltrue([for name, r in var.ci_roles : length(split("/", r.repository)) == 2])
    error_message = "repository は <org>/<repo> の形にしてください。"
  }
  validation {
    condition     = alltrue([for name, r in var.ci_roles : startswith(r.ref, "refs/")])
    error_message = "ref は refs/heads/main の形にしてください(末尾の要素が KV のパスになる)。"
  }
  validation {
    condition = alltrue([
      for name, r in var.ci_roles : r.kv_repo == null || can(regex("^[A-Za-z0-9/_-]+$", r.kv_repo))
    ])
    error_message = "kv_repo は英数字と / _ - だけにしてください。"
  }

  default = {
    # #469 の canary。自パスだけ読めることを CI で確認してから増やす(設計 §7 3.)
    infra-main = {
      repository = "kigawa-net/infra"
      ref        = "refs/heads/main"
    }
    # OneServerMC/infra の Terraform CI 用(OneServerMC/infra#227。BWS トークンを
    # OpenBao 経由で払い出す WIF)。別 org でリポジトリ名が同じ "infra" なので
    # kv_repo で KV のパスを分ける(上の infra-main と衝突させない)。
    oneservermc-infra-main = {
      repository = "OneServerMC/infra"
      ref        = "refs/heads/main"
      kv_repo    = "oneservermc/infra"
    }
  }
}

variable "ci_token_ttl" {
  description = "CI token の TTL(秒。設計 §2 は 300)"
  type        = number
  default     = 300

  validation {
    condition     = var.ci_token_ttl >= 60 && var.ci_token_ttl <= 900
    error_message = "ci_token_ttl は 60〜900 秒。"
  }
}

variable "ci_token_max_ttl" {
  description = "CI token の max TTL(秒。設計 §2 は 600)"
  type        = number
  default     = 600

  validation {
    condition     = var.ci_token_max_ttl >= var.ci_token_ttl
    error_message = "ci_token_max_ttl は ci_token_ttl 以上にしてください。"
  }
}

# Terraform 自身がこの root を管理するための Role(WIF。設計 §5)。
# bound_claims は main の CI だけが通る値に固定する。

variable "terraform_repository" {
  description = "Terraform 用 Role が許可するリポジトリ。main の CI だけが login できる"
  type        = string
  default     = "kigawa-net/infra"

  validation {
    condition     = length(split("/", var.terraform_repository)) == 2
    error_message = "terraform_repository は <org>/<repo> の形にしてください。"
  }
}

variable "terraform_ref" {
  description = "Terraform 用 Role が許可する ref。main の push / main からの手動実行だけ"
  type        = string
  default     = "refs/heads/main"

  validation {
    condition     = startswith(var.terraform_ref, "refs/")
    error_message = "terraform_ref は refs/heads/main の形にしてください。"
  }
}

variable "terraform_token_ttl" {
  description = "Terraform 用 token の TTL(秒。plan+apply が終われば十分)"
  type        = number
  default     = 300

  validation {
    condition     = var.terraform_token_ttl >= 60 && var.terraform_token_ttl <= 900
    error_message = "terraform_token_ttl は 60〜900 秒。"
  }
}

variable "terraform_token_max_ttl" {
  description = "Terraform 用 token の max TTL(秒)"
  type        = number
  default     = 600

  validation {
    condition     = var.terraform_token_max_ttl >= var.terraform_token_ttl
    error_message = "terraform_token_max_ttl は terraform_token_ttl 以上にしてください。"
  }
}
