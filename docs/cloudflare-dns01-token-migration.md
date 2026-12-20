# DNS-01 トークンの Terraform 管理への移行

issue の経緯なし(kigawa-net/infra の Cloudflare API トークン管理)。2026-12-21 時点。

## 状態

| 用途 | 出所 | 状態 |
|---|---|---|
| bao-02 / bao-03 の certbot | `hardware/cloudflare` の `dns01_tokens` (state) | **移行済み**(`hardware/bao-0X` が `terraform_remote_state` で読む) |
| cert-manager (latte-ai、main クラスタ) | 手動 k8s Secret `cloudflare-api-token` | **未移行**(main クラスタ停止中のため) |
| プロバイダ自身のトークン | bws (`var.api_token_bitwarden_id`) | 手動のまま(自己管理は不可) |
| R2 の S3 キー | `r2_tokens.tf` (`cloudflare_account_token`) | 移行済み |
| OpenBao 入口 (Tunnel/Access) | `openbao-edge-token.tf` | 移行済み |

トークンの値は作成時にしか API から返らないため、控えは **terraform state と利用側の保存先**。
state はこの資格情報自身で読む R2 の `infra` バケットにある。

## cert-manager (latte-ai) の切替(手動)

main クラスタ(192.168.1.242)が起動していること。ArgoCD 管理外のため `kubectl` で直接更新する。

```bash
cd hardware/cloudflare
AWS_PROFILE=r2 terraform init -input=false   # 初回のみ
TOKEN=$(AWS_PROFILE=r2 terraform output -json dns01_tokens | jq -r '.cert_manager')

# cluster-issuer.yaml と同じ namespace(latte)。既存 Secret を上書きする
kubectl -n latte create secret generic cloudflare-api-token \
  --from-literal=token="$TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f -

# cert-manager が新しいトークンで 1 回リクエストを成功させるのを確認する
kubectl -n latte describe secret cloudflare-api-token | head -5
# (certificate の renew が走るまで待つか、一度 certificate を削除して再発行して確認する)
```

確認が取れるまで、bws(`592c8dfd-1622-47cb-abb9-b4f00103c2a3`)と
旧の手作りトークン(Cloudflare ダッシュボード)は**削除しない**。

## bao ノードの切替(自動)

`hardware/bao-02` / `hardware/bao-03` は `data.terraform_remote_state.cloudflare_dns01` から
`dns01_tokens` を読み、state に無ければ bws へフォールバックする(#701)。
`terraform apply` で `/etc/letsencrypt/cloudflare.ini` が更新される。

検証(certbot が実際に DNS-01 を通すこと):

```bash
ssh root@<bao> 'certbot certonly --dry-run -a dns-cloudflare \
  --dns-cloudflare-credentials /etc/letsencrypt/cloudflare.ini -d <fqdn>'
# "The dry run was successful." が出れば OK
```

## IP 制限(Client IP Filtering)

- bao 用トークンは **IPv4 と IPv6 の両方**を入れる。certbot(python-cloudflare)は IPv6 で
  Cloudflare に出て、v4 の /32 だけだと `9109 Cannot use the access token from location`
  で失敗する(2026-12-21 dry-run で確認)。
- `hardware/cloudflare/variables.tf` の `bao_0X_public_ip` / `bao_0X_public_ipv6` と、
  ノードの `ip addr` / `host` を一致させること。

## ローテーション

```bash
terraform apply -replace='cloudflare_account_token.dns01["<key>"]'
```

`create_before_destroy` で新トークンを先に作る。値は `terraform output -json dns01_tokens` で取り、
利用側(bao の apply、cert-manager の Secret)へ反映してから、旧トークンを Cloudflare 側で削除する。
