# 手動管理 Secret 台帳

Git にも Bitwarden にも置かず、人間が直接作成・更新する Secret の一覧。
IaC の例外であり、ここに記録されていない手動 Secret を作ってはならない。
解消条件が満たされたら Bitwarden 管理に移し、本台帳から削除する。

## 一覧

| Secret (ns/name) | 内容 | 作成・更新手順 | 解消条件 |
|---|---|---|---|
| `kigawa-net-secret-provider/cloudflare-token-issuer` | Cloudflare bootstrap (account-id, api-token) | Cloudflare ダッシュボードで発行 (Account API Tokens:Edit + Zone:Read) し `kubectl create secret generic` | BWS 復旧後、bootstrap を BWS 項目化し CronJob の `BWS_BOOTSTRAP_ID` を設定したら削除 |
| `argocd/argocd-mcp-token` | mcp-for-argocd 用 ArgoCD API トークン | `argocd-mcp/README.md` の手順で発行・格納 | 恒久手動 (BWS 巻き戻り事故のため BWS 化しない) |
| `kigawa-system-rook-ceph/forgejo-backup` | R2 S3 キー一式 (RESTIC_* / AWS_*) | Cloudflare R2 → API Tokens で発行し直接作成。手順は `rook/backup/README.md` | BWS 復旧後、BitwardenSecret 管理に移行 |
| `*/bitwarden-sec` (全 45 ns 同一値) | BWS machine account トークン | Simone vault で machine account のトークンを再発行し全 ns に配布 | 恒久手動 (全自動化の起点となる root  credential のため) |
| `kigawa-net-opencode/opencode-agent-credentials` | OpenCode エージェント用の kubeconfig (`kubeconfig` キー) と GitHub トークン (`gh-token` キー) | 復旧作業用に限り、`kubectl -n kigawa-net-opencode create secret generic opencode-agent-credentials --from-file=kubeconfig=<path> --from-literal=gh-token=<token>`。Deployment が `/home/kigawa/dev/.secrets` に読み取り専用マウントする | BWS 復旧後、BitwardenSecret(k8s.bitwarden.com/v1)管理に移す。kubeconfig は専用 ServiceAccount + 最小 RBAC に絞る |

## BWS 管理への一時上書き (2026-12 障害対応)

BWS machine token 失効中は、BWS 配下の Secret への直接 patch が
operator に上書きされない (operator 自体が 401 のため)。
BWS 復旧時は以下の収束に注意する:

- `cloudflare-token` ×4 ns: BWS 項目 `7ed1ada5` を新 scoped 値に更新してから復旧させる
- `ai-scheduler` ×2 ns: BWS 参照 ID 修正済みのため同値で収束 (作業不要)
