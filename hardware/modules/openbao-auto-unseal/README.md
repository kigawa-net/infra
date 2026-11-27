# openbao-auto-unseal

OpenBao が Sealed で起動したとき、ノード上の unseal 鍵で自動的に unseal する。**seal 方式は Shamir のまま**で、Auto Unseal(AWS KMS など)ではない。コスト 0・ダウンタイム 0・可逆。

背景: 2026-11-24 と 2026-11-27 に、再起動で Sealed になり人手の unseal 待ちで止まった。時刻分散(#543)と needrestart 除外(#545)で自動更新由来は塞いだが、VPS の再起動・カーネル更新・K8s の Pod 再起動は残る。

## 何をするか

- `/usr/local/lib/openbao/openbao-auto-unseal.sh`(0755)を置く
- `/etc/openbao/auto-unseal/keys.d/`(0700 root)の `*.txt` を順に使い、ローカルの API(`127.0.0.1:8200`、証明書は FQDN で検証)に unseal する
- `openbao-auto-unseal.service`(oneshot)を enable する。`After=/Requires=/PartOf=openbao.service` に加えて `WantedBy=openbao.service` なので、**起動時と openbao の再起動時に引き込まれて走る**(`PartOf` だけでは、停止中の unit は再起動時に起動しない。2026-11-28 の受け入れ試験で確認した)
- OpenBao には触れない(この module の apply で OpenBao は再起動しない)

## 鍵の扱い

- **Terraform は鍵を扱わない**(state に入れない)。`keys.d` へは手動で置く
- 鍵は標準入力から API に渡し、argv・環境変数・ログに載せない
- 意図的に封をしたいとき: `/etc/openbao/auto-unseal.disabled` を作る(kill switch。unit の `ConditionPathExists` で止まる)

### 脅威モデル(重要)

鍵がノードに常駐するため、**ノードが root ごと侵害されたら unseal 鍵も取られる**。これは `static` seal と同じ性質で、「鍵をホストに置かない」という Shamir 本来の利点は失われる。トレードオフとして可用性を取った判断。より強い保証が要るなら Auto Unseal(KMS/HSM)に戻す(docs/openbao-autounseal-design.md)。

## 鍵の配置(初回だけ)

```bash
# 手元から。鍵は標準入力で渡し、リモートのシェル履歴・argv に載せない
for n in 1 2 3; do
  ssh -i ~/.ssh/bao02_key2 root@<host> "install -d -m 0700 /etc/openbao/auto-unseal/keys.d && cat > /etc/openbao/auto-unseal/keys.d/$n.txt && chmod 0600 /etc/openbao/auto-unseal/keys.d/$n.txt" \
    < /home/kigawa/Documents/p/bao/unseal-key-$n.txt
done
```

## 変数

| 名前 | 型 | 説明 |
| --- | --- | --- |
| `host` | string | SSH の接続先(公開 IP) |
| `ssh_user` | string | |
| `ssh_private_key` | string(sensitive) | |
| `sudo_password` | string(sensitive) | |
| `fqdn` | string | 証明書の名前。接続先は 127.0.0.1 に固定し、名前だけこれで検証する |

## 検証

```bash
bash hardware/modules/openbao-auto-unseal/test-openbao-auto-unseal.sh
```

実機では、`systemctl restart openbao` の 10 秒ほど後に `bao status` が `Sealed: false` になること、`journalctl -u openbao-auto-unseal` に「unseal した」が出ることを確認する。

## 対象外

- bao-01(K8s の Pod)。Pod の再起動は 3 台中 1 台なのでクォーラムは保たれる。自動化するなら、同じスクリプトを sidecar か CronJob で動かし、鍵を Secret に置く(クラスタ管理者が読める点は同じトレードオフ)
- Seal 方式の変更(Auto Unseal)はしない
