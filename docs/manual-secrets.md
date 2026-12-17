# 手動管理 Secret 台帳

Git にも Bitwarden にも置かず、人間が直接作成・更新する Secret の一覧。
IaC の例外であり、ここに記録されていない手動 Secret を作ってはならない。
解消条件が満たされたら Bitwarden 管理に移し、本台帳から削除する。

> **2026-12-17 更新**: k8s クラスタの Bitwarden Secrets Manager operator
> (sm-operator) は廃止した。`BitwardenSecret`(k8s.bitwarden.com/v1) による自動同期はなくなり、
> BWS 由来の Secret は**手動作成・手動更新**に戻っている。
> 手順と影響 Secret 一覧(102 件)は kigawa-net/kigawa-net-k8s の
> `docs/sm-operator-removal.md` と、ローカルの
> `~/.local/share/smop-backup{,-extra}/` のバックアップを参照。

## 一覧

| Secret (ns/name) | 内容 | 作成・更新手順 | 解消条件 |
|---|---|---|---|
| `kigawa-net-secret-provider/cloudflare-token-issuer` | Cloudflare bootstrap (account-id, api-token) | Cloudflare ダッシュボードで発行 (Account API Tokens:Edit + Zone:Read) し `kubectl create secret generic` | BWS 復旧後、bootstrap を BWS 項目化し CronJob の `BWS_BOOTSTRAP_ID` を設定したら削除 |
| `argocd/argocd-mcp-token` | mcp-for-argocd 用 ArgoCD API トークン | `argocd-mcp/README.md` の手順で発行・格納 | 恒久手動 (BWS 巻き戻り事故のため BWS 化しない) |
| `kigawa-system-rook-ceph/forgejo-backup` | R2 S3 キー一式 (RESTIC_* / AWS_*) | Cloudflare R2 → API Tokens で発行し直接作成。手順は `rook/backup/README.md` | 恒久手動 (k8s の BitwardenSecret operator は 2026-12-17 に廃止。BWS 項目から手動で値を取得・更新) |
| `*/bitwarden-sec` (全 45 ns 同一値) | BWS machine account トークン | Simone vault で machine account のトークンを再発行し全 ns に配布 | 恒久手動 (全自動化の起点となる root  credential のため) |
| `kigawa-net-opencode/opencode-agent-credentials` | OpenCode エージェント用の kubeconfig (`kubeconfig` キー) と GitHub トークン (`gh-token` キー) | 復旧作業用に限り、`kubectl -n kigawa-net-opencode create secret generic opencode-agent-credentials --from-file=kubeconfig=<path> --from-literal=gh-token=<token>`。Deployment が `/home/kigawa/dev/.secrets` に読み取り専用マウントする | 恒久手動 (operator 廃止済みのため BWS から手動取得)。kubeconfig は専用 ServiceAccount + 最小 RBAC に絞る |

## BWS 由来 Secret の更新手順 (2026-12-17 以降)

k8s の BitwardenSecret operator は廃止した (kigawa-net-k8s `docs/sm-operator-removal.md`)。
BWS 由来の Secret を更新するときは:

1. BWS の該当項目を更新する (値の正本は BWS / OpenBao)
2. クラスタの Secret を手動更新する: `kubectl -n <ns> patch secret <name> -p '{"stringData":{...}}'`
3. 値を取り込む必要がある Pod は再起動する

背景: 2026-12 障害対応時に BWS machine token 失効で operator が 401 を返し、
手動 patch が上書きされない事象があった。operator 廃止により上書きは起きない。
`cloudflare-token` ×4 ns は BWS 項目 `7ed1ada5` の値に収束済み。
