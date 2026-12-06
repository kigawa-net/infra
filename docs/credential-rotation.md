# 認証情報の棚卸しとローテーション手順

issue #199 / #447。公開リポジトリのため、**この文書には値も UUID も書かない**。値は Bitwarden Secrets Manager(BWS)などの非公開の管理先だけに置く。

## 原則

- 正本は **BWS**。Terraform は `lib/bws-retry.sh` の `bws_get_value` 経由でだけ読む(`bws` を直接呼ばない。CLAUDE.md の規約)。
- **使い回しをやめる**。特にノードの sudo パスワードと Cloudflare の API トークンは、用途・ホストごとに分ける。
- 公開リポジトリに入った値は、**漏えい済みとして扱う**。履歴の書き換えより先に **rotate / revoke** する。
- 変更した日付・対象・実行者は、非公開の台帳に記録する(issue には完了の有無だけを書く)。

## 置き場所

| 場所 | 用途 | 備考 |
|---|---|---|
| BWS(プロジェクト `infra` など) | Terraform / CI が読む秘密の正本 | `*_bitwarden_id` 変数で参照。id を変えずに値だけ更新できる |
| GitHub Actions secrets | `BWS_ACCESS_TOKEN`(BWS の機械アカウント)、`BGP_SUDO_PASSWORD`(CI が一時的に使う sudo パスワード) | 環境 `production` / `cloudflare-production` に secret は無い |
| Kubernetes Secret | ArgoCD / manifest から注入する runtime の秘密 | リポジトリには平文を置かない |
| OpenBao | MAAS の SSH 鍵・webhook token など(#440) | unseal 鍵・root token は BWS に置かない |
| tfstate(R2) | `sensitive` の値が入り得る | バケットの権限を最小にする。state も秘密として扱う |

## 主な認証情報

- **ノードの sudo パスワード**: `sudo_password_bitwarden_id`(各 host)と GH `BGP_SUDO_PASSWORD`。同じ値を使い回している場合は、ホストごとに分ける。#441 で渡し方(標準入力)は安全になったが、値の共有は別問題。
- **SSH 鍵**: `ssh_key_bitwarden_id`、CI の `SSH_PRIVATE_KEY`、WireGuard の各秘密鍵。
- **Cloudflare API トークン**: Terraform provider 用、OpenBao の certbot(DNS-01)用、R2 用。用途ごとにスコープを分ける。
- **BWS 機械アカウントのアクセストークン**: CI の `BWS_ACCESS_TOKEN`。
- **MAAS API キー / 管理者資格情報**。
- **EasyTier のネットワーク秘密**: `easytier_network_secret_bitwarden_id`。
- **通知 webhook**: `sealed_alert_webhook_bitwarden_id`。
- **kubeadm join token / certificate key**: 短命。漏えい時は再発行。
- **GitHub App / CI token**(admin-panel の CI ポリシー)。

## ローテーション手順(共通)

1. 新しい値を、同じ権限・同じスコープで発行する。
2. BWS の同じ secret を更新する(id を変えない)。新しい secret にする場合は `*_bitwarden_id` も更新する。
3. 対象ホスト/モジュールの `terraform plan` を PR で確認する。ネットワーク系は **No changes のときだけ**マージする。
4. main マージで apply する(または該当ホストで手動適用)。
5. 「確認観点」で動作を確かめる。
6. 旧値を revoke する。
7. 非公開の台帳に記録する。

## 種別ごとの注意

- **sudo パスワード**: 変更すると `sudo -S` を使う全モジュールと CI の `BGP_SUDO_PASSWORD` に影響する。順序は「BWS 更新 → GitHub secret 更新 → 次の apply」。ホストごとに分ける場合は変数も分ける。
- **WireGuard の鍵**: 変更はトンネル断になる。1 本ずつ、カナリアしてから外部経路で確認する(#238)。
- **Cloudflare トークン**: provider 用と certbot 用を分離する。DNS-01 用は `_acme-challenge` の編集だけに絞る。
- **BWS アクセストークン**: 新トークンを発行 → `BWS_ACCESS_TOKEN` を更新 → 旧トークンを revoke。CI の次回実行で確認する。
- **OpenBao の unseal 鍵 / root token**: 設計どおり BWS に置かない。ローテーションは `docs/openbao-*.md` の手順に従う。
- **kubeadm join**: 漏えい時は `kubeadm token delete` と証明書キーの再生成。`join_info` は次回 apply で取り直す。

## 確認観点

- `terraform plan` が **No changes**(ネットワーク系モジュール)。
- BGP の隣接状態、VIP の到達性、DNS(`dig @192.168.1.103`)、WireGuard の handshake、OpenBao の sealed 状態。
- 外部経路: `curl --resolve <host>:443:<Cloudflare の IP>` を数回。
- CI の次の apply が成功すること。

## 検知と再発防止

- **GitHub secret scanning + push protection**: 2026-12-02 に有効化(public リポジトリ)。
- **`.github/workflows/secret-hygiene.yml`**: `lib/test-sudo-password-quote.sh` を PR と main push で実行し、sudo パスワードのコマンド文字列への埋め込みを検出する(#441)。
- non-provider patterns と validity checks は現在無効(GitHub Advanced Security が必要)。必要なら gitleaks などを CI に追加する。
- 既存の履歴は書き換えていない。**rotate を優先**し、history rewrite の要否は別途判断する。

## 未完了(#447)

- 実際の値のローテーション(sudo パスワード、MAAS、Cloudflare、BWS)。
- 使い回している認証情報の分離。
- 非公開の台帳への記録。
