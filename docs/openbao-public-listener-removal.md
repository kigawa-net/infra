# OpenBao 公開 listener 削除の作業手順

> **2026-12-06 の状態: 現状は適用しない。** 公開 UI（8200）は Forgejo PR #20 で
> **意図的に公開**する方針に変わり、`public_listener_enabled` 変数自体が main から
> 外れている（`openbao.hcl.tpl` は無条件で `${host}:8200` の listener を描き、
> `host-hardening` の `tcp_ports_on_public_interface` が ufw を許可する）。
> 本手順は、方針が戻って listener を外す場合の手順として残す。
> 外部から見た状態の検査は `.github/workflows/openbao-exposure-check.yml` が行う。

2026-12-02、issue #469。`hardware/modules/openbao-node` の `public_listener_enabled`（既定 true）を、ノードごとに false にして公開 IP の listener を外す。**この手順は OpenBao の再起動を伴う（通常は起動時の auto-unseal で自動復帰する）**。

## 前提

- **`openbao-auto-unseal.service` が有効で、`/etc/openbao/auto-unseal/keys.d` に鍵があること**（2026-11-27 から稼働）。再起動後は数十秒で自動 Unseal される。通常は鍵保持者の立ち会いは不要。鍵が無い・壊れている場合だけ、手動 Unseal（3 名）が必要。
- bao-02 / bao-03 に SSH（root）でき、WireGuard / Overlay の経路が正常。
- `ufw` の `8200/tcp on eth0` は削除済み（2026-12-02）。変更は `/etc/ufw/user.rules` に保存されており、再起動後も維持されることを確認済み。外部公開チェックが通っている。
- 現在の leader を確認する。**leader を最後に**適用する。
- apt の自動更新と重ならない時間に行う（`apt-upgrade-window` と `needrestart-exclude` は設定済み）。
- 可能ならスナップショットを取る。取れない場合は、少なくとも `/etc/openbao/openbao.hcl` と unit をバックアップする。

## 影響

- `public_listener_enabled` を変えると `null_resource.openbao_node` が置換され、`openbao.service` が再起動する。
- 再起動したノードは **Sealed** になる。Unseal するまで、そのノードは API を返さない。
- 1 ノードずつ適用するので、残り 2 ノード（bao-01 を含む）で quorum を維持する。**2 ノードを同時に再起動しない**。

## 手順

### 1. 事前確認

```bash
# 各ノードで
ssh root@<host>
export BAO_ADDR=https://127.0.0.1:8200 BAO_TLS_SERVER_NAME=<fqdn>
bao status -format=json | jq '{sealed,initialized,ha_enabled,leader_address}'
```

- leader のノードを記録する（最後に適用する）。
- 外部から 8200 が閉じていることを確認する（`openbao-exposure-check` の直近の成功、または作業端末から TCP 接続がタイムアウトすること）。

### 2. bao-02 の plan（leader でないことを確認してから）

```bash
./hardware/run.sh bao-02 plan \
  -var='public_listener_enabled=false' \
  -var='metrics_auth_field_enabled=false' \
  -out=/tmp/bao-02-listener.tfplan
./hardware/run.sh bao-02 show /tmp/bao-02-listener.tfplan
```

- `metrics_auth_field_enabled=false` も同じ再起動で適用できる（任意）。OpenBao 2.7.2 が無視している `unauthenticated_metrics_access` を消し、起動時の警告を止める。metrics は既定で認証必須のまま。
- listener だけを外す場合は、この var を省略してよい。

- `null_resource.openbao_node` の置換（1 to add / 1 to destroy）以外の差分が無いことを確認する。
- plan ファイルは Secret を含み得る。共有・コミットせず、作業後に削除する。
- CI の main apply を使う場合は、root の `module "openbao_node"` に `public_listener_enabled = false` を入れた PR を、**1 ノードずつ**マージする（bao-02 → bao-03）。PR の plan で `openbao_node` の置換だけを確認する。

### 3. bao-02 に適用

```bash
./hardware/run.sh bao-02 apply -input=false /tmp/bao-02-listener.tfplan
```

適用後、openbao が再起動する。`openbao-auto-unseal.service` が有効なら、数十秒で自動的に Unseal される。

### 4. bao-02 の復帰確認（自動 Unseal。失敗したときだけ手動）

```bash
export BAO_ADDR=https://127.0.0.1:8200 BAO_TLS_SERVER_NAME=bao-02.kigawa.net
bao status   # sealed: false になるまで待つ
journalctl -u openbao-auto-unseal --since "-5 min" --no-pager | tail
```

`sealed: false` になったら完了。Sealed のままなら、鍵保持者 3 名で手動 Unseal する（**鍵をコマンドライン引数に出さない**）。

```bash
# 保管者 3 名が、それぞれ次を実行（キーは画面に出さない）
read -rsp 'unseal key: ' K; echo
printf '%s\n' "$K" | bao operator unseal
unset K
```

### 5. bao-02 の確認

```bash
bao status -format=json | jq '{sealed,initialized,ha_enabled,leader_address}'
curl -sk -o /dev/null -w '%{http_code}\n' https://10.250.0.1:8200/v1/sys/health
```

- もう 1 台（bao-03）から `https://10.250.0.1:8200/v1/sys/health` に到達できること。
- 外部から `207.231.111.196:8200` が閉じていること。
- `bao operator raft list-peers` が使える token があるなら、3 voter と quorum を確認する。

### 6. bao-03（leader）に同じ手順

leader の場合は、apply で leader 選出が起きる。手順 2〜5 を bao-03 に対して行う。

- 適用後に `bao status` の `leader_address` が bao-01 / bao-02 に移っていることを確認する。
- 外部から `143.203.220.195:8200` が閉じていること。

### 7. 最終確認

- 両ノードとも `sealed: false`、`initialized: true`。
- 内部の health が 200（leader）または 429（standby）。
- 外部から 8200/8201 が閉じている（`openbao-exposure-check` が成功）。
- 監視（Sealed / Raft / API）にアラートが無い。
- plan ファイル `/tmp/bao-*-listener.tfplan` を削除する。

## ロールバック

listener を戻す場合も、同じく再起動と Unseal を伴う。

```bash
./hardware/run.sh bao-02 plan -var='public_listener_enabled=true' -var='metrics_auth_field_enabled=true' -out=/tmp/bao-02-listener-rollback.tfplan
./hardware/run.sh bao-02 show /tmp/bao-02-listener-rollback.tfplan
./hardware/run.sh bao-02 apply -input=false /tmp/bao-02-listener-rollback.tfplan
# 手順 4 と同じく Unseal
```

## やってはいけないこと

- **既定値を false にした PR をマージしない**。main の apply は複数 root を並列に適用するため、bao-02 と bao-03 が同時に再起動して quorum を失う。
- 2 ノードを同時に適用しない。
- Unseal 鍵を、コマンドライン引数・ログ・issue・チャットに書かない。
- plan ファイルを共有・コミットしない。

## 記録

日時、実行者、各ノードの apply 結果、Unseal の時刻、`bao status`、外部チェックの結果、ロールバックの有無を、非公開の台帳に記録する。
