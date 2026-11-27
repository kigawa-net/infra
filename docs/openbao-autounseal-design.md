# OpenBao の Auto Unseal(AWS KMS)設計と移行手順

2026-11-27 版。対象は bao-01(K8s の StatefulSet)/ bao-02 / bao-03 の 3 ノード。

> **2026-11-28 追記: この案は採用しなかった。** 運用コストを抑える方針となり、seal 方式は Shamir のまま「起動時に鍵で unseal する」方式([openbao-auto-unseal.md](openbao-auto-unseal.md)、PR #548)を採用した。この文書は方式の比較と、将来 Auto Unseal に移る場合の手順・リスクの記録として残す。

## 1. なぜやるか

いまは Shamir 3-of-5 の手動 Unseal 運用で、ノードが再起動するたびに人手が要る。実際に 2026-11-24 と 2026-11-27 の 2 回、Sealed のままサービスが止まった(前者は `openbao-node` の変更マージ、後者は APT 自動更新 → needrestart)。

再発防止として (a) 自動更新の時刻分散、(b) needrestart からの除外を入れた(#543, #545)。ただしこれは「起きた再起動」を減らすだけで、次の経路は残る。

- VPS の計画外再起動(ホストのメンテナンス)
- カーネル更新後の再起動
- bao-01 の Pod 再起動(kubelet / containerd の再起動、ノードのメンテナンス)
- `openbao-node` の設定変更を伴う apply(構造上、setup script が走れば再起動する)

Auto Unseal なら、これらすべてで自動的に復帰する。

## 2. 方式の選択

| 方式 | 可用性 | 秘密の置き場所 | 判断 |
| --- | --- | --- | --- |
| Shamir(現状) | 手動 | 手元(3-of-5) | 障害のたびに停止する |
| `static` seal | 自動 | 各ノードのファイル | 鍵がノードに常駐する。実質「unseal 鍵をホストに置く」のと同じで、セキュリティ上の利点が無い。テスト用 |
| `transit` seal | 自動 | 別の OpenBao | 自分自身を解錠するために別の OpenBao が要る(循環)。別クラスタを維持するコストに見合わない |
| `awskms` seal | 自動 | AWS KMS(鍵は AWS の外に出ない) | **採用**。IAM 資格情報はノードに置くが、鍵そのものは置かない。ノードが侵害されても KMS の鍵は取り出せない |

### 注意: 2.7 では awskms はプラグイン

OpenBao 2.7.0 で vendor 系の built-in seal が削除され、`awskms` は [openbao-plugins](https://github.com/openbao/openbao-plugins) の KMS プラグインになった(公式ドキュメント「Vendor-specific built-in Auto Unseal mechanisms」)。

- プラグイン: `openbao-plugin-kms-aws` **v0.1.1**(2026-10-26 リリース)
- 資材: `openbao-plugin-kms-aws_linux_amd64_v1.tar.gz`
- SHA256: `f00ebed7fa1cbec080e0fed908e167125bc14b266df7e4af845f82aa4650ed4e`

`plugin_directory` を設定し、宣言的に plugin を登録する(`kms` プラグインは API で登録できない。sealed 状態でも読める必要があるため)。

```hcl
plugin_directory = "/usr/local/lib/openbao/plugins"

plugin "kms" "awskms" {
  command   = "openbao-plugin-kms-aws"
  version   = "v0.1.1"
  sha256sum = "f00ebed7...ed4e"
}

seal "awskms" {
  region     = "ap-northeast-1"
  kms_key_id = "alias/openbao-unseal"
}
```

AWS の資格情報は **conf に書かない**。環境変数(`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`)で渡す。bao-02/03 は systemd の `EnvironmentFile`(`/etc/openbao/seal.env`、0600 root)、bao-01 は K8s の Secret。

## 3. AWS 側の構成(IaC)

`hardware/aws-openbao/`(新規 root)を想定。state は既存の R2 backend 方針に合わせる。

- KMS キー(対称、`enable_key_rotation = true`)、エイリアス `alias/openbao-unseal`
- キーポリシー: アカウント root と `openbao-unseal` ロール/ユーザーだけに `kms:Encrypt` / `kms:Decrypt` / `kms:DescribeKey` / `kms:GenerateDataKey*`(不要なら最小化)
- 専用 IAM ユーザー `openbao-unseal`: 上記 3 アクションのみ。アクセスキーは 1 組だけ作り、**bws に保存**(Terraform state に入れない。`aws iam create-access-key` を手動で 1 回)
- 削除保護: KMS キーの削除は 7〜30 日の待機が必須。加えて「このキーを消すと OpenBao はバックアップからも復旧不能」と明記し、削除は手順書の承認制にする

リージョンは `ap-northeast-1`(既定プロファイルの region)。アカウントは `403873842606` を想定(SSO プロファイル名。**要確認**: `aws sts get-caller-identity` で裏取りする)。

## 4. ノード側の変更

### bao-02 / bao-03(systemd、`modules/openbao-node`)

1. プラグインを固定バージョン・SHA256 検証つきで取得し、`/usr/local/lib/openbao/plugins/openbao-plugin-kms-aws`(0750, root)に置く
2. `openbao.hcl` に `plugin_directory` / `plugin "kms" "awskms"` を追加
3. `openbao.service` に `EnvironmentFile=/etc/openbao/seal.env` を追加(既存の `Environment=` と併用)
4. `seal "awskms"` は**移行時にだけ**追加する(後述)。それまでは plugin の登録だけを先に入れる(seal が無いので Shamir のまま。再起動しても従来どおり手動 unseal)

`openbao-node` は変更すると再起動が走る点に注意。プラグイン導入の apply 自体が 1 回再起動を起こすので、**unseal 鍵を手元に用意して実施する**。

### bao-01(K8s、`kigawa-net-k8s` リポジトリ)

- 現状: `readOnlyRootFilesystem: true`、non-root(uid 100)、公式イメージにプラグインは入っていない
- 対応: `plugin_directory` を emptyDir にし、initContainer でプラグインを取得・検証して置く(curl か busybox のイメージを digest 固定で使う)。ConfigMap に plugin 登録、Secret に AWS 資格情報
- 代替案(より素直): 公式イメージ + プラグインを固めた自前イメージを Harbor に置く。運用はこちらのほうが単純だが、ビルド経路を増やす
- **このリポジトリとは別 PR**。bao-01 は最後に移行する(移行は全ノード同時ダウンタイムなので、順序は 2→3→1 のどれでもよいが、Pod が一番クセがある)

## 5. 移行手順(ダウンタイムあり)

公式の [Seal Migration](https://openbao.org/docs/concepts/seal/) に従う。**Shamir → Auto はクラスタ全体の短時間停止が必須**。

前提:
- 事前に Raft スナップショット(`bao operator raft snapshot save`)を取得し、`/home/kigawa/Documents/p/bao/` 配下に保管
- unseal 鍵 5 つが手元にあること(移行時に 3 つ使う)
- KMS キーと IAM 資格情報が 3 ノードで疎通すること(`aws kms describe-key` 相当を bao から。実体は起動時の health check で確認)
- 低トラフィックの時間帯に実施。所要は 15〜30 分を見込む

手順(アクティブが bao-01 の場合):

1. standby を 1 台止める(bao-02)。`seal "awskms"` を conf に追加して起動。`bao operator unseal -migrate` を **Shamir 鍵 3 つ**で実行(この鍵は回復鍵として引き継がれる)。auto-unseal されて起動し、`seal-status` が `migration: true` になることを確認
2. bao-03 も同じ手順。1 台ずつ、前のノードが戻ってから次へ(クォーラム維持)
3. アクティブ(bao-01)を step down して、移行済みの standby を leader にする。leader のログで移行完了を確認し、Raft 経由で情報が複製されるのを待つ
4. 旧アクティブ(bao-01)を止め、conf を `seal "awskms"` のみにして起動。自動で unseal される
5. 3 ノードすべての conf を「新しい seal だけ」に揃える。standby はそのまま再起動、アクティブは leader 交代時に再起動
6. 回復鍵(recovery keys)が生成されていることを確認し、**unseal 鍵と同じ場所に保管**(`/home/kigawa/Documents/p/bao/recovery-key-*`)。以後の `generate-root` などは回復鍵で行う

確認:
- `bao status` が 3 ノードとも `sealed: false` / `type: shamir` から `type` が auto 系に変わる
- 各ノードで `systemctl restart openbao` しても自動で unseal される(受け入れ試験)
- `bao kv list secret/` が読める
- `openbao-sealed-alert` の通知が来ない(来たら KMS か資格情報の問題)

## 6. ロールバック

- 手順 1〜2(standby の移行)は、conf から `seal` ブロックを外して再起動し、**Shamir 鍵で unseal すれば元に戻る**(移行は leader に伝播する前なら各ノードで独立)
- 手順 3 以降(leader が移行)は、Raft のキーリングが新しい封印方式でラップされる。戻すには snapshot からの復元が要る。**だから手順 3 の前に snapshot を再取得する**
- KMS 側の障害: 資格情報の誤り・キーポリシーの誤りは、conf を `seal` 無しに戻して手動 unseal すれば復旧できる(ただし leader 移行後は不可)

## 7. リスクと運用

- **KMS キーを消すと復旧不能**(バックアップからも)。エイリアスとキー ID を文書と bws に記録し、削除は承認制
- IAM アクセスキーは 3 ノードに置く。ローテーション手順(新キー作成 → bws 更新 → apply → 旧キー無効化)を決めておく
- 回復鍵は unseal 鍵と同じ扱い。無くすと `generate-root` 等ができなくなる
- Auto Unseal 後も「Sealed アラート」は残す。意味が「KMS / 資格情報の異常」に変わるので、閾値はそのまま(1 ノードで即通知)でよい
- `health_check_enabled`(既定 true)で KMS 不調を事前に検知できる。ログの警告を拾う

## 8. 作業順序と承認ポイント

| # | 作業 | 状態 |
| --- | --- | --- |
| 1 | AWS SSO 再ログイン(`aws sso login --profile AdministratorAccess-403873842606`) | **要ユーザー操作**(トークン切れ) |
| 2 | `hardware/aws-openbao`(KMS キー・IAM)を実装 → apply | 未着手 |
| 3 | アクセスキーを bws に保存 | 未着手 |
| 4 | `openbao-node` にプラグイン導入(seal なし)を実装 → bao-02/03 に apply(1 回再起動 = unseal 必要) | 未着手 |
| 5 | `kigawa-net-k8s` にプラグイン導入(bao-01) | 未着手 |
| 6 | 移行リハーサル(可能なら別クラスタで) | 未着手 |
| 7 | 本番移行(ダウンタイム、snapshot、承認) | 未着手 |

現時点の安全側の状態: Shamir のまま。自動更新由来の再起動は #543 と #545 で塞いである。
