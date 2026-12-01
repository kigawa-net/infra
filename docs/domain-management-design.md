# ドメイン・DNS 一元管理 設計書(対象: `kigawa.net`)

**状態:** 設計案(レビュー前)
**対象リポジトリ:** `kigawa-net/infra`(公開 DNS の Terraform、内部 DNS のゾーンファイル)
**関連:** `kigawa-net/kigawa-net-k8s`(Ingress・証明書)、`docs/network.md`、`docs/ingress-routing.md`

---

## 1. 目的

「ドメインの一元管理」を、次の 2 つに分けて実現する。

1. **公開 DNS(`kigawa.net`)を Terraform 化する** — Cloudflare の UI で触るレコードをなくす。今回の対象は `kigawa.net` のみとし、他ドメインは別管理のままにする。
2. **単一のホスト定義から自動生成する** — ホスト名ごとの「公開レコード」「内部レコード」を 1 つの定義ファイルに書き、Cloudflare レコードと Knot ゾーンファイルをそこから生成する。ホスト追加のときに 2〜3 箇所を別々に編集する状態をやめる。

登録(レジストラ)・更新期限の一元化は本 design の対象外とし、棚卸し(Phase 0)で実態を把握したうえで別途判断する。

---

## 2. 現状(事実)

### 2.1 管理場所が分かれている

| 層 | 管理場所 | 範囲 | 反映方法 |
| --- | --- | --- | --- |
| 公開 DNS | `hardware/cloudflare/` | `kigawa.net` のみ | `cloudflare-apply-v2.yml`(main push、承認後 apply) |
| 内部 DNS | `hardware/zones/*.zone` | `kigawa.net`, `onemc.world` | k8s1/k8s2/k8s4 の `module "knot"` がファイル内容を配布 |
| Ingress | `kigawa-net-k8s` | `*.kigawa.net` と一部の外部ドメイン | ArgoCD |
| TLS | cert-manager(ワイルドカード `*.kigawa.net`) + 個別 Certificate | ドメインごとに異なる | cert-manager |

- Cloudflare の root module は `zone_id` を 1 つだけ持つ(`hardware/cloudflare/variables.tf:7-11`)。レコードは 1 件 1 リソースで列挙されている(`hardware/cloudflare/main.tf:32-296`)。
- 内部ゾーンは k8s1/k8s2/k8s4 の 3 箇所で同じ `file(".../zones/*.zone")` を読んでいる(`hardware/k8s1/main.tf:169-173`、k8s2:219-223、k8s4:830-834)。
- 内部ゾーンの反映は Knot の `zone-reload` で、**SOA Serial が増えたときだけ**効く(`hardware/modules/knot/main.tf:20-44`)。Serial の上げ忘れを防ぐため `scripts/validate-zone-serial.sh` がある(issue #273)。
- drift 検知は `latte-dev` の A レコード 1 件だけ(`hardware/cloudflare/drift.tf`)。しかも provider v4 に「同名複数レコードを返す data ソース」が無いため、Cloudflare API を直接 `curl` している(`drift.tf:32-53`)。
- 公開 DNS の Terraform は provider `~> 4.0`(`hardware/cloudflare/versions.tf:18-22`)。Access も同じ root で管理している(`access.tf`)。

### 2.2 対象外のドメイン(別管理)

今回は `kigawa.net` のみを対象とする。次のドメインは別管理のままにし、この design では変更しない。

- `onemc.world`(内部ゾーンは `hardware/zones/` で管理、公開 DNS は管理外)
- `shifutomo.com` / `pixelsia.net`(経路・管理場所ともこのリポジトリの外)

2026-11-30 の棚卸しでは、使用した `CLOUDFLARE_API_TOKEN` に見えたのはアカウント `kigawa` の `kigawa.net` だけだった。他ドメインはスコープ外か別アカウントにあり、必要になった時点で Phase 4 として追加する。結果は `docs/domain-inventory.md`(ACME の一時レコードは除外)。

### 2.3 ホスト追加の手順が分散している

現在、新しいホストを公開するには最低でも次の 3 つを別々に行う。

1. `hardware/cloudflare/main.tf` にレコードを追加(ワイルドカード `*.kigawa.net` で足りる場合は不要)
2. 内部 DNS が要る場合は `hardware/zones/kigawa.net.zone` に追記し、SOA Serial を上げる
3. `kigawa-net-k8s` に `Ingress`(`ingressClassName: haproxy`)を追加

ワイルドカードで済むホストは 3 だけで、内部名や MC(DNS-only)・別ドメインは 1 と 2 も必要になる。定義が 1 箇所に無いため、追加漏れ・値の不一致(drift)が起きる。実際に `latte-dev` では LAN IP の重複レコードが残り、外部クライアントの約半数が失敗した(issue #528)。

---

## 3. 目標と非目標

### 目標

- `kigawa.net` の公開レコードが Terraform の管理下にあり、UI での手作業が無い。
- ホスト 1 件につき 1 つの定義(公開値・内部値・proxied・TTL・Ingress の要否)を書けば、公開レコードと内部ゾーンが生成される。
- 定義と実態の差分(drift・余計なレコード・Serial 上げ忘れ)を CI が検出する。
- 既存レコードの移行は **plan が no-op** であることを合格条件にする(実際の DNS 回答を変えない)。

### 非目標(この design では決めない)

- レジストラの一本化・移管・更新期限管理(Phase 0 の棚卸し結果を見て別途)。
- Knot を CoreDNS / ExternalDNS に置き換えること(代替案として 5 節に記載)。
- Cloudflare の Access / R2 / Workers の設定を DNS 定義に統合すること(同じ root にあるが別関心事。移行時の影響だけ扱う)。

---

## 4. 設計

### 4.1 全体像

```
                       hardware/dns/records.yaml   ← 唯一の情報源(人が編集)
                                  │
              ┌───────────────────┴───────────────────┐
              │                                       │
   Terraform (yamldecode + for_each)        scripts/gen-dns.py
              │                                       │
   Cloudflare の各ゾーン                      hardware/zones/*.zone
   (cloudflare_dns_record.public[...])       (SOA Serial を自動更新)
              │                                       │
      cloudflare-apply-v2.yml                  k8s1/k8s2/k8s4 の knot
              │                                       │
        公開 DNS (Cloudflare)                  内部 DNS (Knot)
```

- **公開**は Terraform が YAML を直接読む(生成物をコミットしない)。`for_each` のキーは各レコードの `id`(同名・同 type の重複を避けるため)。
- **内部**は Knot がテキストのゾーンファイルしか読めないため、同じ YAML から生成した `.zone` をコミットする。CI が「生成結果とコミット内容が一致すること」を検査する。
- 定義ファイルの置き場所は `hardware/dns/` とし、既存の `hardware/cloudflare/` は当面そのまま(backend の state key を変えない)。

### 4.2 定義ファイルのスキーマ

`hardware/dns/records.yaml`(案):

```yaml
# ゾーン単位の設定。Cloudflare の zone_id と、内部 DNS の SOA/NS を持つ。
zones:
  kigawa.net:
    cloudflare:
      zone_id: ac52b110a9b655a56a9738d95bc28591
      account_id: e9f30fd43ef4cc3d46050e34dad5c811
    internal:
      enabled: true
      soa_mname: ns.kigawa.net.
      nameservers: [ns.kigawa.net.]
      contact: contact.kigawa.net.
      default_ttl: 86400
  onemc.world:
    cloudflare:
      zone_id: TBD          # 公開 DNS は対象外
    internal:
      enabled: true
      soa_mname: ns.onemc.world.
      nameservers: [ns.kigawa.net.]
      contact: contact.kigawa.net.
      default_ttl: 86400

# レコード。public と internal の両方を書ける。片方だけなら省略する。
# id は for_each のキー。同名・同 type のレコードが複数あっても一意にする。
records:
  # ワイルドカード(公開は Cloudflare プロキシ、内部は HAProxy Ingress)
  - id: wildcard
    zone: kigawa.net
    name: "*"
    public:   { type: CNAME, content: web-base.kigawa.net, proxied: true }
    internal: { type: A, content: 10.0.0.240 }

  # apex
  - id: apex
    zone: kigawa.net
    name: "@"
    public: { type: CNAME, content: web-base.kigawa.net, proxied: true }

  # アプリ用ホスト。内部だけ別 IP に向ける例。
  - id: harbor
    zone: kigawa.net
    name: harbor
    public:   { type: A, content: 74.208.55.86, proxied: false }
    internal: { type: A, content: 10.0.0.240 }
    ingress: true

  # MC は Cloudflare プロキシを通せない(TCP 25565)。DNS-only を明示する。
  - id: mc
    zone: kigawa.net
    name: mc
    public:   { type: CNAME, content: base.kigawa.net, proxied: false }
    internal: { type: A, content: 10.0.0.241 }

  # メール系
  - zone: kigawa.net
    name: "@"
    public: { type: MX, content: kigawa.sakura.ne.jp, priority: 0 }
  - zone: kigawa.net
    name: _dmarc
    public: { type: TXT, content: "v=DMARC1; p=quarantine; aspf=r; adkim=r" }
```

規約:

- `name` は Cloudflare と同じくゾーン相対。apex は `@`、ワイルドカードは `*`。生成時に内部ゾーンでは `@` → ゾーン名、`*` → `*.ゾーン名` に変換する。
- `public` が無いレコードは Cloudflare に作らない。`internal` が無いレコードは内部ゾーンに入れない。
- `proxied` は必須(既定値に頼らず明示する)。`ttl` は省略時 1(auto)。
- `ingress: true` は「そのホストの Ingress が `kigawa-net-k8s` に存在するはず」という宣言。Phase 5 の整合チェックでのみ使う。
- ACME の `_acme-challenge` は定義しない(クライアントが動的に作る。現行 `main.tf:208-210` の方針を維持)。
- 同じ `(zone, name, type)` を 2 回書いたら CI でエラーにする(重複レコード事故の防止)。

### 4.3 公開 DNS(Terraform)

`hardware/cloudflare/` を次の形に変える。

```hcl
locals {
  dns = yamldecode(file("${path.module}/../dns/records.yaml"))

  zone_ids = { for name, z in local.dns.zones : name => z.cloudflare.zone_id }

  public_records = {
    for r in local.dns.records : r.id => merge(r.public, {
      zone = r.zone
      name = r.name
    })
    if try(r.public, null) != null
  }
}

resource "cloudflare_dns_record" "public" {
  for_each = local.public_records

  zone_id  = local.zone_ids[each.value.zone]
  name     = each.value.name
  type     = each.value.type
  content  = each.value.content
  proxied  = each.value.proxied
  ttl      = try(each.value.ttl, 1)
  priority = try(each.value.priority, null)
}
```

現時点(Phase 2)は provider v4 の `cloudflare_record` で、同じ形を `zone_id = var.zone_id` として実装している。

ポイント:

- **複数ゾーン**: `zone_id` をゾーン名から引く。root module は 1 つのまま、state も 1 つ。
- **複数ゾーン対応(将来)**: `zones` に足すだけで、そのドメインのレコードが `for_each` の対象になる。今回の `zones` は `kigawa.net` のみ。他ドメインを足すときは、そのゾーンを読めるトークン権限が必要になる。
- **既存レコードの移行**: `moved` ブロックで 1 件ずつ新しいアドレスへ移す。例:

  ```hcl
  moved {
    from = cloudflare_record.harbor
    to   = cloudflare_dns_record.public["kigawa.net/harbor/A"]
  }
  ```

  移行 PR では `terraform plan` が **No changes** になるまで直す。レコードの追加・削除・値変更は混ぜない。
- **余計なレコードの検知**: provider v5 の `cloudflare_dns_records` data ソース(同名複数件を返せる)でゾーンごとの実レコードを取り、定義との差集合を `check` で警告する。現行の `drift.tf` の `curl` 実装は不要になる。
- **ゾーン設定**: `cloudflare_zone_settings_override` は v5 で廃止されるため、`cloudflare_zone_setting`(設定キーごとのリソース)へ移す。`kigawa.net` 以外のゾーンにも同じ設定(ssl=full, min_tls_version=1.2 など)を適用するかは Phase 4 でゾーンごとに決める。

### 4.4 内部 DNS(生成スクリプト)

`scripts/gen-dns.py`(Python 3、PyYAML)が `hardware/dns/records.yaml` から `hardware/zones/<zone>.zone` を生成する。CI では `pip install pyyaml` してから実行する。

- 出力は現行の書式(`$ORIGIN`, `$TTL`, SOA, NS, レコード)を保つ。
- **SOA Serial の自動更新**:
  - ゾーンごとに、SOA 以外の正規化した内容の SHA-256 を計算し、ゾーンファイルに `; generated-hash: <hash>` として埋める。
  - hash が前回と同じなら **Serial を据え置き、ファイルもバイト単位で同一**にする(無変更 apply で reload を起こさない)。
  - hash が変わったら `max(YYYYMMDD00, 旧 Serial + 1)` を新しい Serial にする。同日に複数回変えても単調増加する。
- `--check` は「生成結果がコミット済みの `.zone` と一致するか」だけを見る(書き込まない)。CI の必須チェックにする。
- 既存の `scripts/validate-zone-serial.sh` は残す(生成スクリプトを迂回した手編集に対する二重の防波堤)。

k8s1/k8s2/k8s4 の `locals { knot_zones = ... }` は変更しない。生成物のパスが同じため、CI の「変更された zone を参照するモジュールだけ apply」もそのまま動く(`.github/workflows/terraform-v2.yml:115-140`)。

### 4.5 CI と差分検知

| 検査 | タイミング | 失敗時の扱い |
| --- | --- | --- |
| YAML スキーマ・重複キー・必須項目 | PR | fail |
| `gen-dns.py --check`(生成物の一致) | PR | fail |
| `validate-zone-serial.sh` | PR | fail |
| `terraform plan`(公開 DNS) | PR | 差分をレビュー。移行 PR は no-op 必須 |
| drift(定義に無い実レコード) | plan 時 | 警告(現行と同じ。直す apply を妨げない) |
| `ingress: true` と k8s の Ingress の一致 | Phase 5 | 警告から開始 |

### 4.6 Ingress・証明書との関係

- `*.kigawa.net` は Cloudflare のワイルドカード DNS と cert-manager のワイルドカード証明書で足りるため、**ホスト追加時に DNS 定義は不要**なのが現状。この場合も `records.yaml` に `ingress: true` だけ書く(または「ワイルドカードで足りる」ことをコメントで残す)運用にする。
- `shifutomo.com` / `pixelsia.net` / `onemc.world` は対象外(別管理)。今回の `kigawa.net` はワイルドカード証明書で足りる。
- Ingress マニフェストの生成は **この design では行わない**(別リポジトリ・別ライフサイクル)。まずは「DNS 定義にある `ingress: true` のホストが k8s 側にもあるか」を検査するに留める。

### 4.7 provider v5 への移行

現行 v4 では複数レコードの data ソースが無く、drift 検知のためだけに `curl` している。v5 に上げると次が楽になる。

- `cloudflare_dns_record` + `for_each`
- `cloudflare_dns_records` data ソース(同名複数件・全件)
- `cloudflare_zone_setting`

一方で破壊的変更がある。

- `cloudflare_record` → `cloudflare_dns_record`(`moved` で移行)
- `cloudflare_zone_settings_override` → `cloudflare_zone_setting`
- `cloudflare_access_application` / `cloudflare_access_policy` → `cloudflare_zero_trust_access_application` / `..._policy`
- R2 などの一部リソース名・属性変更(`hardware/cloudflare/r2.tf` を確認)

移行は **DNS 定義の変更と混ぜない**。provider 更新 + `moved` + import だけで plan no-op にする PR を 1 本作り、その後で YAML 化する。

### 4.8 棚卸し(Phase 0)

対象は `kigawa.net` のみ。`scripts/inventory-dns.sh` で全レコードを `docs/domain-inventory.md` に出力した(2026-11-30 時点で 33 レコード。ACME challenge 29 件は除外)。

他ドメイン(`onemc.world` / `shifutomo.com` / `pixelsia.net`)は今回の対象外。必要になった時点で、管理アカウント・レジストラ・経路を確認して `zones` に追加する(Phase 4)。

---

## 5. 代替案との比較

| 案 | 概要 | 利点 | 欠点 | 判定 |
| --- | --- | --- | --- | --- |
| **A. YAML + Terraform/生成(本設計)** | 1 つの YAML から公開 Terraform と内部 zone を生成 | 既存構成を保てる。差分がレビューしやすい。外部依存なし | 生成物のコミットが要る。Terraform とスクリプトの 2 経路 | **採用** |
| B. ExternalDNS | k8s の Ingress/Service から Cloudflare と内部 DNS を自動登録 | ホスト追加が Ingress だけで済む | 所有権(TXT registry)と Terraform の競合。静的な MX/TXT は結局手書き。drift の原因が増える | 将来の選択肢 |
| C. ゾーンごとに root module を分割 | `hardware/cloudflare-kigawa-net` など | blast radius が小さい | module と state が増える。共通定義が分散する | 却下(まず 1 root) |
| D. DNS 管理 SaaS(Terraform Cloud 等) | 外部で状態管理 | UI と履歴 | 既存の R2 backend / CI を捨てる理由が無い | 却下 |
| E. Cloudflare Registrar へ集約 | 登録・更新も Cloudflare | 更新管理が 1 箇所 | 移管の手間・TLD 制約・既存メール設定への影響 | 対象外(必要になったら別途判断) |

---

## 6. 移行計画

各 Phase は独立した issue / PR とし、**前の Phase の plan が no-op であること**を次の Phase の開始条件にする。

### Phase 0: 棚卸し

- `scripts/inventory-dns.sh` で `kigawa.net` の全レコードを Markdown/TSV に出力する(トークンは出力しない)。
- 出力をもとに、レジストラ、更新期限、経路、メール設定を `docs/domain-inventory.md` にまとめる。
- 失効している `bws` 資格情報は今回使わず、`CLOUDFLARE_API_TOKEN`(環境変数)を使った。恒久運用では Bitwarden / OpenBao のどちらに置くかを決める。
- 合格条件: `docs/domain-inventory.md` に `kigawa.net` の全レコードが出ており、Terraform の定義と突き合わせられる。

### Phase 1: provider v5 + 複数ゾーン対応の土台

- provider を v5 に上げ、`moved` / import で既存リソースを移す。ゾーン設定と Access も移行。
- `zone_id` を `zones` map に変える(まだ 1 ゾーン)。
- 合格条件: `terraform plan` が No changes。`cloudflare-apply-v2.yml` の承認フローは維持。
- **実装済み** (PR #572)。provider v5、`cloudflare_dns_record`、`cloudflare_zone_setting`(4 件 import)、Access の `zero_trust_*` に移行。
- `cloudflare_zone_settings_override` は v5 に存在しないため、state から外してから apply した(4 imported / 0 added / 3 changed / 0 destroyed)。直後の plan は No changes。

### Phase 2: `kigawa.net` の公開レコードを YAML 化

- `hardware/dns/records.yaml` を作り、`main.tf` の `cloudflare_record` を `for_each` に置き換える。
- `moved` を 1 レコードずつ書く。値は変えない。
- 合格条件: plan no-op。`dig` の回答が移行前後で一致。
- **実装済み** (PR #570、28 レコード)。drift 検知は #575 で全レコード化済み。

### Phase 3: 内部ゾーンの生成

- `scripts/gen-dns.py` と `--check` を追加。`kigawa.net.zone` と `onemc.world.zone` を生成物に置き換える。
- 最初の生成で Serial が上がるが、内容は同一であることを `diff` で確認する(コメント・順序の差だけ)。
- 合格条件: `gen-dns.py --check` が green。k8s1/k8s2/k8s4 の apply 後、`dig +short k8s.kigawa.net @10.0.0.53` と `onemc.world` の代表レコードが期待値。
- **実装済み** (この PR)。`records.yaml` の `internal` から生成。初回 Serial は `kigawa.net` 2026113004 / `onemc.world` 2026113000。レコード集合は旧ファイルと完全一致(23 / 10 件)を確認。
- CI の `detect-modules` で `python3 scripts/gen-dns.py --check` を実行する。

### Phase 4: 他ドメインの追加(今回は対象外)

- `kigawa.net` 以外は別管理のまま。必要になったら、管理アカウント・トークン・証明書を確認して `zones` に 1 ゾーンずつ追加する。
- 追加時の合格条件: plan no-op、`dig @1.1.1.1` の回答が移行前後で一致。

### Phase 5: Ingress・証明書の整合(任意)

- `ingress: true` のホストと k8s の Ingress を突き合わせる検査を追加。
- ワイルドカード証明書の対象外ドメインの Certificate を一覧化。
- 合格条件: 不一致 0 件(または意図的な除外を明示)。
- **実装済み** (この PR)。`scripts/check-ingress.py` が `records.yaml` の `ingress:` 宣言と `kubectl get ingress -A -o json` を比較する。CI ではなく手動/クラスタ到達可能な環境で実行する。

### Phase 6: 運用ドキュメント

- `docs/network.md` に「DNS レコードの変更手順」を追記(この PR)。
- ロールバックは、直前のコミットに戻して apply する(`git revert` → PR → apply)。

---

## 7. リスクと対策

| リスク | 影響 | 対策 |
| --- | --- | --- |
| 全レコードを 1 つの `for_each` に入れる | 1 行の誤りで複数レコードが消える | 移行は `moved` のみで plan no-op を必須にする。apply は Environment 承認のまま。削除が含まれる plan はレビューで止める |
| Cloudflare トークンの権限不足 | 他ゾーンで 403、plan 失敗 | Phase 0 でアカウントスコープのトークン(最小権限)を用意。ゾーンごとのトークンにも対応できるよう `zones` に token 参照を持たせる余地を残す |
| provider v5 の破壊的変更 | Access/R2 が plan 差分になる | 移行 PR を分離し、plan no-op を確認してから次へ。Access は現行の「許可条件を変えない」ことをテスト |
| MC・ACME・private IP の制約 | プロキシで TCP が通らない/レコードが作れない | `proxied: false` を明示。ACME は定義対象外。private IP は Cloudflare に置かず内部のみ |
| 内部ゾーンの Serial 据え置き | apply 成功なのに DNS が古い | 生成スクリプトの hash 比較 + 既存 `validate-zone-serial.sh` |
| 定義と Ingress のずれ | DNS はあるが 404 / 証明書エラー | Phase 5 の整合チェック。`ingress: true` を宣言させる |
| R2 backend にロックが無い | 同時 apply で state 競合 | 既存の `concurrency: terraform-apply` を維持。cloudflare と hardware を同じ group で直列化済み |
| 別リポジトリ(k8s)との二重管理 | ホスト追加が完全には 1 箇所にならない | 本 design では DNS の一元化まで。Ingress 生成は別 issue で判断 |

---

## 8. 未確定事項(レビューで決めたい)

決定済み:

- 対象は `kigawa.net` のみ。`onemc.world` / `shifutomo.com` / `pixelsia.net` は対象外(Phase 4)。
- レジストラ統合・更新期限管理は今回のスコープ外。
- 公開 DNS は既存の `hardware/cloudflare/` に置く(backend の state key を変えない)。

1. **provider v5 へ上げてよいか**: Access / R2 の移行を含むため、別 PR で時間を取れるか。
2. **Ingress まで生成するか**: `kigawa-net-k8s` の Ingress をこの YAML から生成するか、整合チェックだけにするか。
3. **内部 DNS の将来**: Knot + 生成ファイルを続けるか、ExternalDNS / CoreDNS へ寄せるか(本案は現状維持)。

---

## 9. 参考

- `hardware/cloudflare/main.tf`, `variables.tf`, `drift.tf`, `access.tf`, `versions.tf`
- `hardware/zones/kigawa.net.zone`, `hardware/zones/onemc.world.zone`
- `hardware/modules/knot/main.tf`
- `scripts/validate-zone-serial.sh`
- `scripts/inventory-dns.sh`(Phase 0 の棚卸し。`--tsv` / `--zone` / `--include-acme` 対応)
- `docs/domain-inventory.md`(2026-11-30 時点の `kigawa.net` の棚卸し結果)
- `.github/workflows/terraform-v2.yml`, `.github/workflows/cloudflare-apply-v2.yml`
- `docs/network.md`(内部 DNS)、`docs/ingress-routing.md`(公開経路)
- `docs/istio-ingress-migration-design.md`(外部ドメインの未確定事項)
- issue #273(zone Serial)、#528(latte-dev の重複レコード)
