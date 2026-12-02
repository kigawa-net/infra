# CI の trust boundary: PR plan と production secret

2026-12-02、issue #188。`terraform-v2.yml` の PR plan は、PR のコードを実行しながら production の secret とネットワークに触れる。どこが境界で、何を段階的に分離するかを整理する。

## 1. 守る資産

- `BWS_ACCESS_TOKEN`(sudo パスワード、SSH 秘密鍵、Cloudflare API トークン、R2 の資格情報を読める)
- R2 の Terraform state(**sensitive 値を含み得る**)
- WireGuard 経由の production LAN / Kubernetes control-plane
- self-hosted runner(worker1/4/5)のホスト
- 間接的に、Cloudflare / Keycloak / OpenBao の管理操作

## 2. 現在のフロー

`terraform-v2.yml`:

1. `detect-modules` が変更された root を決める。
2. `terraform` job が matrix(最大 1 並列)で、BWS から資格情報を取得し、R2 backend を init し、必要なら WireGuard を張って `plan` する。
3. `main` への push のときだけ `apply` する。

`plan` でも次は実行される。

- provider の設定・認証
- `data` source(外部 API、`data "external"` の bash)
- `local-exec`(あれば)
- 変数・module の評価

`remote-exec` は apply 時だけだが、`data "external"` は plan 時に任意の bash を実行でき、環境変数(`BWS_ACCESS_TOKEN` など)を読める。

## 3. 脅威モデル

| 主体 | 得られるもの | 影響 | 現在の制御 |
|---|---|---|---|
| fork からの PR | secret なし | なし | GitHub が secrets を渡さない。2026-12-02 に workflow 側でも明示的に skip |
| 同一 repo の branch 作成者 | PR の plan 経由で production secret | secret の持ち出し、state の reading | **レビューのみ**(技術的な制御なし) |
| 侵害されたコラボレータ | 同上 | 同上 | 同上 |
| 侵害されたAction/依存 | CI の token | 同上 | SHA pin、Dependabot は未有効 |

**重要**: 同一 repo の `pull_request` では、GitHub は **PR head の workflow ファイル**を使う。したがって、write 権限のある人が workflow 自体を書き換える PR を作ると、review が通る前に secrets を使うコードを実行できる。fork PR の skip だけでは、この経路は塞げない。

## 4. 目標

- **PR**: credential 不要の `fmt` / `validate` / lint を常に実行する。
- **production credential が必要な plan**: protected environment の承認後にだけ実行する、または read-only / plan 専用の資格情報を使う。
- **apply**: `main` のみ。必要なら environment の承認を要求する。
- **PR 用 WireGuard**: 到達先を必要最小限にする(全 `10.0.0.0/24` を渡さない)。

## 5. 段階的な移行

1. **(済み)** fork PR では credential を要する plan job を実行しない(`terraform-v2.yml` の `if`)。
2. credential 不要の `terraform fmt -check` / `validate` を PR 用に分ける。
3. `production-plan` environment を作り、required reviewers を設定する。plan job をその environment に移す(または `environment:` を付ける)。
4. BWS の read-only token と、plan 用の R2 読み取り専用キーを用意できるなら、PR plan はそれを使う。
5. PR 用 WireGuard peer の `AllowedIPs` を、plan が必要とする state / API だけに絞る。
6. 承認者・緊急時の bypass・監査ログの保存先を決める。

## 6. 未決事項

- plan の承認者と、承認の頻度(すべての PR か、`hardware/**` の変更だけか)。
- BWS / R2 で、read-only の資格情報を発行できるか。
- self-hosted runner を使う module(k8s-worker3/5 など)の扱い。runner 上で PR コードを実行するため、別の境界が必要。
- `workflow_dispatch` の plan を誰が実行できるか。

## 7. issue #188 の完了条件との対応

- 未承認 PR から BWS token を使えない → 段階 3/4。
- 未承認 PR から production LAN に到達できない → 段階 3/5。
- PR で credential 不要の validation → 段階 2。
- 承認境界の定義 → 本書 §4/§5。
- apply を main / 手動承認に限定 → 現状 main のみ。environment 承認は段階 3。
- threat model の文書化 → 本書。
