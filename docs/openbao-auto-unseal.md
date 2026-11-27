# OpenBao の起動時自動 unseal(Shamir のまま)

2026-11-28 決定。**Auto Unseal(AWS KMS)は採用しない**(運用コストを抑えるため)。代わりに、Shamir のまま「起動時に鍵で unseal する」方式にする。

- ねらい: 再起動で Sealed になっても人手を待たずに戻す
- 利点: 追加コスト 0、ダウンタイム 0、seal 方式を変えないので可逆
- 弱点: 鍵がノードに常駐する(ノード侵害なら鍵も取られる)。Auto Unseal の「鍵がノードに無い」性質は得られない
- 実装: `hardware/modules/openbao-auto-unseal`

## 経緯

2026-11-24(openbao-node の変更マージ→再起動)と 2026-11-27(APT 自動更新 → needrestart→再起動)に、Sealed のままサービスが止まった。まず再起動の原因を減らす対策を入れた。

- #543: `apt-daily-upgrade.timer` の時刻をノードごとにずらす(同時再起動を避ける)
- #545: needrestart の自動再起動から `openbao.service` を外す

これでも、VPS の再起動・カーネル更新・kubelet/containerd の再起動による Sealed は残る。Auto Unseal(AWS KMS)は年 $13 程度で解消できるが、[比較と移行手順](openbao-autounseal-design.md)を見て、コストと移行リスク(全停止 15〜30 分、KMS キー削除で復旧不能)を避ける判断をした。

## 動き

`openbao-auto-unseal.service` は `After=/Requires=/PartOf=openbao.service`、`WantedBy=openbao.service` の oneshot。

> 注意: `PartOf` だけでは、停止中の unit は openbao の再起動時に起動しない(2026-11-28 の受け入れ試験で実際に Sealed のままになった)。`WantedBy=openbao.service` で引き込む。設定を変えたときは `systemctl reenable` で古い symlink を消す。

- OpenBao の起動時・`systemctl restart openbao` 時に走る
- API が上がるまで最大 120 秒待ち、`seal-status` が sealed のときだけ、`/etc/openbao/auto-unseal/keys.d/*.txt` を順に使って unseal する
- 3 鍵で unsealed になれば終了。足りなければ失敗してログに残す(Sealed アラートが来る)
- `/etc/openbao/auto-unseal.disabled` があれば動かない(意図的に封をするとき)

鍵は Terraform を通さない。標準入力で API に渡す。詳しくは [module の README](../hardware/modules/openbao-auto-unseal/README.md)。

## 対象

- bao-02 / bao-03(systemd): 対応済み(このリポジトリ)
- bao-01(K8s の Pod): 未対応。3 台中 1 台なので、Pod が Sealed でもクォーラムは保たれる。自動化するなら sidecar か CronJob で同じスクリプトを動かし、鍵を Secret に置く(ノードに鍵を置くのと同じトレードオフ)
