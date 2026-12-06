# OpenBao の復旧手順と、復元試験の記録

設計は `docs/openbao-implementation-design.md` §7、バックアップの仕組みは `hardware/modules/openbao-backup/README.md`。
**バックアップは、復元できて初めて意味がある。** このファイルは、復元の手順と、試験の記録を持つ。

## 前提

- バックアップは、ionos-01 の `openbao-backup.timer`(6 時間おき)が、Raft のスナップショットを age(公開鍵)で暗号化して、B2 のバケット `kigawa-net-bao`(Object Lock)に置く。世代は `6h/`、`daily/`、`weekly/`、`monthly/`、`adhoc/`。各ファイルに、側ファイル `<key>.sha256` がある。
- **復号の秘密鍵は、オフラインと Bitwarden にだけある**(ホストにも、この repo にも、会話にも置かない)。
- 復元に必要なもの: ① 暗号化スナップショット(B2)、② age の秘密鍵、③ **スナップショットの時点の Unseal 鍵(5 つのうち 3 つ)**。③ が無いと、復元しても Unseal できない。

## 復元の手順(隔離した環境で。通常の復旧も、同じ手順)

1. 対象の世代を選び、B2 から、暗号化スナップショットと、側ファイル `.sha256` を取得する(読み取り権限のキー)。`sha256sum` が側ファイルと一致しなければ、使わない。
2. **秘密鍵を持つ人間が**、復号する: `age -d -i <秘密鍵> -o raft.snap <取得したファイル>`。
3. 復元先の OpenBao ノードを起動し、**初期化して Unseal する**(復元先の鍵は、使い捨て)。
4. `bao operator raft snapshot restore -force raft.snap`(別の初期化をしたノードへの復元には `-force` が要る。**本番の復旧で、既存の Raft の構成と合うノードに戻すときは、`-force` を付けない**)。
5. **スナップショットの時点の鍵で、Unseal する**(復元後は、barrier の鍵が、スナップショットの元の鍵に戻る)。token も、スナップショットの時点のものに戻る。**復元先で作った試験用の token は、無効になる。**
6. 確認: `bao auth list`、`bao policy read <名前>`、`bao read auth/approle/role/<名前>`、KV の canary の読み取り。
7. 後片付け: `shred -u raft.snap`、データのディレクトリを消し、`unset BAO_TOKEN`。

### 注意(試験で分かったこと)

- **403 `permission denied` は、無効な token でも、権限がない場合でも出る。** 復元の直後は、試験用の token が無効になっているので、403 になる。`BAO_TOKEN` の環境変数は、`bao login` で保存した token より優先される。`unset BAO_TOKEN` してから `bao login` で、スナップショットの時点の root token を入れ直す。
- 本番のクラスタに復元するときは、リーダーのノードに復元する(他のノードは、リーダーから複製される)。復元の前に、**必ず、直前のスナップショットを追加で取る**(`openbao-backup.sh --reason pre-restore`)。

## 通常の再起動(Sealed)は自動で復帰する

2026-11-27 から Auto Unseal が動いている。ノードの再起動や Pod の作り直しで Sealed になっても、起動時に自動で Unseal される(bao-01 は StatefulSet の auto-unseal サイドカー、bao-02/03 は systemd の openbao-auto-unseal.service)。手動で Unseal するのは、次の場合だけ:

- `/etc/openbao/auto-unseal/keys.d`(bao-02/03)や Secret `openbao-unseal-keys`(bao-01)の鍵が無い・壊れている
- 復元試験、または鍵を入れ替えた直後

手動で行うときは、各ノードで `BAO_ADDR=https://127.0.0.1:8200 bao operator unseal` を 3 回(鍵は標準入力で渡し、コマンドラインに残さない)。Sealed の検知は、ノードの systemd timer(openbao-sealed-alert)と、K8s からの Blackbox Probe(`openbao-health-*`)の二重。

## Unseal 鍵の保管の実態(2026-11-05 確認)

設計(`docs/openbao-implementation-design.md` §5)は「5 名の保管者へ、個別の公開鍵で暗号化して配る」だが、**実態は異なる。**

| 項目 | 実態 |
|---|---|
| 保管者 | **1 人**(複数人への分散はしていない) |
| 保管先 | **2 か所: オフライン媒体と Bitwarden** |
| 各保管先の個数 | **未確認**(下の「要確認」) |

**既知のリスク(許容している)**
- 保管者が 1 人なので、その人が必要な個数(3 つ)を揃えられる状態なら、1 人で Unseal できる。分散保管による相互牽制は効かない。
- Bitwarden は、アカウントの侵害でオンラインから読める。**Bitwarden だけで 3 つ以上を持つ構成なら、Bitwarden の侵害で Unseal できる**(復号の age 秘密鍵も Bitwarden にあるため、バックアップの復号と合わせて 1 か所の侵害で成立しうる)。
- 逆に、3 つ以上を持つ保管先が 1 つも無ければ、1 か所を失うと Unseal できなくなる。

**要確認(保管者が、鍵の値を出さずに確認する)**
- [ ] 各保管先に、鍵が何個あるか(**どちらか 1 つの保管先だけで 3 個以上**を持つか、**1 か所を失っても残りで 3 個**そろうか)
- [ ] 保管者が不在になったときの手順(委任・`rekey`)

## 復元試験の記録

### 2026-10-28(1 回目)

| 項目 | 内容 |
|---|---|
| 目的 | バックアップから、本番の構成(認証方式・Policy・AppRole)が復元できるか |
| スナップショット | `6h/20261028T121843Z.raft.snap.age`(22,241 バイト、暗号化後) |
| 復元先 | 手元の PC の、使い捨ての 1 ノード(OpenBao 2.7.2、`127.0.0.1` だけ、Raft ストレージ) |
| 結果 | **合格** |
| 確認できたこと | 復号に成功(age の公開鍵と秘密鍵が一致)/ 側ファイルの sha256 が一致 / Raft の構成が本番のもの(5 分割・しきい値 3、`cluster_name` も本番)に戻った / 本番の鍵 3 つで Unseal できた / `approle/`、Policy `openbao-backup`、AppRole の role(`token_ttl 10m`、`token_num_uses 10`、CIDR 制限 `10.250.0.2/32` など)がすべて戻った |
| 確認できていないこと | KV の Secret の復元(この時点では、Secret が 1 つも入っていない)。復元にかかる時間(RTO)の実測。bao-02 / bao-03 の 2 ノードの本番への復元 |
| 所要時間(おおよそ) | 取得・復号・起動・初期化・復元・Unseal・確認で、30 分程度(手作業、待ちを含む) |
| 次回の予定 | Secret が入ったあと、月次で再実施する。KV の canary の読み取りを含める |

### 2026-11-05(2 回目。KV の canary を含む)

| 項目 | 内容 |
|---|---|
| 目的 | KV の Secret が復元できるか。復元にかかる時間(RTO)の実測。リーダーが bao-01 の状態でのバックアップ |
| 事前の canary | `secret/`(KV v2)を作り、`secret/canary/restore-drill` に `canary-20261105T043958Z` を書いた(本番に残している) |
| スナップショット | `adhoc/restore-drill/20261105T051905Z.raft.snap.age`(38,113 バイト、暗号化後)。リーダー bao-01 から取得 |
| 復元先 | 手元の PC の、使い捨ての 1 ノード(OpenBao 2.7.2、`127.0.0.1` だけ、Raft ストレージ) |
| 結果 | **合格** |
| 確認できたこと | 側ファイルの sha256 が一致 / 復号に成功 / 5 分割・しきい値 3 の構成に戻った / 本番の鍵 3 つで Unseal できた / `secret/canary/restore-drill` が復元された(KV の復元は初めて確認)/ `approle/`、`oidc-google/`、Policy `admin`・`openbao-backup` が戻った / AppRole の `token_bound_cidrs` が取得時点の `[10.250.0.2 172.16.8.0]` だった |
| 所要時間 | 取得(B2 のコンソールから zip)〜復号〜起動・初期化〜restore〜Unseal〜確認で、約 15〜20 分(05:19 → 約 05:37 UTC。**手作業・待ちを含む、1 ノードへの復元**) |
| 確認できていないこと | bao-02/bao-03 の 2 ノードの、本番への復元。「鍵が 3 つ集まるまでの時間」(今回は手元に鍵が揃っていた) |
| 見つかった問題 | リーダーが bao-01 に移った 11-05 00:51 UTC から、定期バックアップが 307 で失敗していた(#465)。bao-01 を接続先に足し、token の CIDR に `172.16.8.0/32` を足して解消(#466) |
| 注意 | 確認用に貼られた出力に root token が含まれた。取り消しを推奨した |

## 未実装

- 月次の自動復元テスト(使い捨ての環境で、復号の秘密鍵を使わずに、どこまで検証できるかの設計が要る。秘密鍵は、自動化のホストに置かない)。
- 別経路からの sha256 の検証。
- 四半期の災害復旧演習(全ノード消失からの再構築)。
