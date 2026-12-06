output "jwt_auth_path" {
  description = "JWT auth backend のマウントパス"
  value       = vault_jwt_auth_backend.github.path
}

output "jwt_audience" {
  description = "GitHub Actions の ID token の audience"
  value       = var.jwt_audience
}

output "ci_roles" {
  description = "作られる Role / Policy と、その Role が読める KV のパス"
  value = { for name, r in local.ci : name => {
    repository  = r.repository
    ref         = r.ref
    policy_name = r.policy_name
    kv_data     = "kv/data/ci/${r.repo_short}/${r.ref_short}"
    kv_metadata = "kv/metadata/ci/${r.repo_short}/${r.ref_short}"
  } }
}
