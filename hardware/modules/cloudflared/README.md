# modules/cloudflared

OpenBao の外部入口(#469 Phase 2、設計
[`docs/openbao-phase2-auth-design.md`](../../../docs/openbao-phase2-auth-design.md) §1)の
**connector** をノードに入れる。

- `hardware/cloudflare` が作った Tunnel(`config_src=local`)の credentials と、
  ingress を含む `config.yml`、systemd unit を置き、`cloudflared` を起動する。
- 同じ Tunnel に bao-02 / bao-03 の2台が参加し、Cloudflare 側が健康な方へ流す。
- 裏側は**各ノードの loopback**(`https://127.0.0.1:8200`)。`originServerName` は
  ノードの FQDN にし、証明書の SAN と一致させて名前検証を通す。

## 前提

- **SSH は root**。この module は sudo パスワードを使わない(`/etc/cloudflared` を自分で作る)。
- Tunnel の credentials は root 側の `data.terraform_remote_state` が
  `hardware/cloudflare` の state から読む。**git にも BWS にも置かない**。
- ノードから `github.com` の releases に届くこと(バイナリの取得先)。

## 有効化

`hardware/bao-02` / `hardware/bao-03` の `cloudflared_enabled`(既定 `false`)を `true` にする。
**1台ずつ**: bao-02 で apply → 確認 → 次の PR で bao-03。

```bash
# 個別に試す場合(workflow_dispatch)
gh workflow run terraform-v2.yml --ref <branch> -f dir=hardware -f module=bao-02 -f command=plan
gh workflow run terraform-v2.yml --ref <branch> -f dir=hardware -f module=bao-02 -f command=apply
```

## 置き物

| パス | 権限 | 中身 |
|---|---|---|
| `/usr/local/bin/cloudflared` | 755 | リリースのバイナリ(checksum 検証済み) |
| `/etc/cloudflared/` | 700 | 目録 |
| `/etc/cloudflared/<tunnel-id>.json` | 600 | credentials(AccountTag / TunnelID / TunnelSecret) |
| `/etc/cloudflared/config.yml` | 644 | tunnel・ingress(秘密は入らない) |
| `/etc/systemd/system/cloudflared.service` | 644 | unit(`Restart=always`) |

## 確認

```bash
systemctl is-active cloudflared          # active
journalctl -u cloudflared -n 30          # connector が tunnel に参加したログ
curl --resolve <hostname>:443:<Cloudflare IP> -sS -o /dev/null -w '%{http_code}\n' https://<hostname>/ui/
```

`config.yml` と unit は Terraform が描画するので、直すなら variables / tpl を直して apply する。
setup script は起動が active にならなければ失敗する(apply が赤になる)ので、放置で壊れない。

## バージョン更新

`cloudflared_version` と `cloudflared_sha256` を一緒に変える。sha256 は
`https://github.com/cloudflare/cloudflared/releases/download/<tag>/cloudflared-linux-amd64` の
SHA256(release の checksum ファイルと突き合わせてから)。**1台ずつ apply** する。
