# OpenBao 公開 listener 削除の作業手順

2026-12-02、issue #469。`hardware/modules/openbao-node` の `public_listener_enabled`（既定 true）を、ノードごとに false にして公開 IP の listener を外す。**この手順は OpenBao の再起動と Unseal を伴う**。

## 前提

- **Unseal 鍵保持者 3 名**（Shamir 5/3）が待機している。再起動後は 3 名が揃うまで API は 503。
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

### 3. bao-02 に適用

```bash
./hardware/run.sh bao-02 apply -input=false /tmp/bao-02-listener.tfplan
```

適用後、ノードは Sealed になる。

### 4. bao-02 を Unseal

ノードに SSH し、**鍵をコマンドライン引数に出さない**。

```bash
export BAO_ADDR=https://127.0.0.1:8200 BAO_TLS_SERVER_NAME=bao-02.kigawa.net
bao status   # sealed: true を確認
# 保管者 3 名が、それぞれ次を実行（キーは画面に出さない）
read -rsp 'unseal key: ' K; echo
printf '%s\n' "$K" | bao operator unseal
unset K
```

`bao status` が `sealed: false` になったら完了。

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
