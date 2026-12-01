# Forgejo の git 認証を OIDC にする(SSH 証明書方式)

2026-12-02 時点。ステータス: **実装済み**。step-ca は ArgoCD 管理(`platform-stepca-app`)、
git の証明書は offline refresh token でゼロタップ更新、MetalLB の DNS VIP 衝突も解消済み。
関連: `docs/forgejo-design.md`、`docs/ingress-routing.md`、`docs/network.md`。

## 1. 目的と結論

Forgejo の **Web ログインは既に Keycloak OIDC** だが、git クライアント(clone / push)は
アクセストークンか長期 SSH 鍵のままだった。これを **Keycloak OIDC で発行する短命 SSH 証明書**
に置き換える。

```
開発者
  step ssh login account@kigawa.net
    └─ ブラウザ -> Keycloak(realm develop、MFA)
       -> step-ca が SSH user certificate を発行
          principals = [メールのローカル部, メールアドレス]
          lifetime   = 16h
       -> ssh-agent に鍵と証明書を追加
  git push ssh://git@git-ssh.kigawa.net/kigawa-net/infra.git
    └─ 10.0.0.63:22 -> Forgejo 内蔵 SSH サーバー
       -> 証明書の principal(メール)で Forgejo ユーザーを特定
```

- **OIDC が使われるのは証明書の発行時だけ**。git の通信自体は通常の SSH 証明書認証。
- 長期の SSH 公開鍵もアクセストークンも、人の git 操作には使わない。
- CI / 自動化は従来どおり scoped token(`ci-bot`)を使う。ブラウザを開けないため対象外。

### なぜ Forgejo の OAuth2(git-credential-oauth)ではないか

Forgejo 17 は OAuth2 provider を内蔵しており、`git-credential-oauth` で HTTPS の git 認証も
できる。ただし OAuth2 トークンは **スコープ未実装でユーザーの全権限**になり、ブラウザが必須で、
CI には使えない。Keycloak の身元を直接使う SSH 証明書方式を採る。

## 2. 構成

| 要素 | 値 |
|---|---|
| CA | `step-ca` 0.30.2、namespace `platform-stepca` |
| CA の URL | `https://ca.kigawa.net`(内部 DNS -> MetalLB VIP `10.0.0.64:443`) |
| CA の保存 | PVC 1Gi `rook-ceph-rbd`(`/home/step`)。暗号化された鍵と Badger DB |
| OIDC | Keycloak realm `develop`、confidential client `step-ca`、redirect `http://127.0.0.1:10000`、Device Grant 有効 |
| 管理 | ArgoCD `platform-stepca-app`(platform リポジトリの `stepca/`)。Secret と PVC は別管理 |
| SSH 公開鍵 | `ssh://git@git-ssh.kigawa.net`(内部 DNS -> MetalLB VIP `10.0.0.63:22`) |
| Forgejo | `SSH_DOMAIN=git-ssh.kigawa.net`、`SSH_AUTHORIZED_PRINCIPALS_ALLOW=email`、`SSH_TRUSTED_USER_CA_KEYS=<step-ca の SSH user CA 公開鍵>` |
| 証明書の寿命 | 16h(step-ca の既定)。git 実行時に offline refresh token で自動更新する(§5.6) |

**外部公開しない。** `ca.kigawa.net` と `git-ssh.kigawa.net` は内部 Knot DNS にだけ A レコードを
置く。Cloudflare の `*.kigawa.net` ワイルドカード(Ingress 10.0.0.240)には載せない。
リモートから使うときは WireGuard に入る(設計書 D-14 と同じ)。

VM 側の対応関係:

| 経路 | 変更 |
|---|---|
| `ca.kigawa.net` | 内部 Knot -> `10.0.0.64`。step-ca が 9000 で待ち、Service が 443 に変換 |
| `git-ssh.kigawa.net` | 内部 Knot -> `10.0.0.63`。Service `forgejo-ssh` が 22 -> 2222 |
| Web | 従来どおり `git.kigawa.net` -> Ingress -> `forgejo:3000` |

## 3. 決定事項

| ID | 決定 | 理由 |
|---|---|---|
| D-15 | git の人の認証は **step-ca の SSH ユーザー証明書**。Keycloak OIDC で発行 | 長期鍵・トークンを配らない。MFA を発行時に強制できる |
| D-16 | 証明書の principal は **メールアドレス**。Forgejo は `SSH_AUTHORIZED_PRINCIPALS_ALLOW = email` | step-ca の既定 principal にメールが含まれる。Forgejo 側はメールの activated が必要 |
| D-17 | CA はクラスタ内(PVC + パスワード Secret)。root のオフライン保管はしない | 運用負荷を優先。失っても再初期化と再ログインで復旧できる(証明書は 16h) |
| D-18 | CA と SSH は内部 VIP + 内部 DNS のみ。Cloudflare に出さない | CA の攻撃面を LAN / WireGuard に限定する |
| D-19 | CI は対象外。`ci-bot` の scoped token を使い続ける | `step ssh login` はブラウザ前提。自動化には向かない |
| D-20 | MetalLB の VIP は明示指定する(`10.0.0.63` / `10.0.0.64`) | `main-pool` が DNS VIP `10.0.0.53` を含み、自動割当で衝突した(§7) |

## 4. 変更したファイル

`platform` リポジトリ(ブランチ `wt/forgejo-oidc-ssh`、base は `wt/forgejo-auto-registration`):

| ファイル | 変更 |
|---|---|
| `stepca/namespace.yaml` | 新規。Namespace `platform-stepca` |
| `stepca/stepca.yaml` | 新規。Service / StatefulSet / PVC。初回に `step ca init --ssh` と OIDC provisioner 登録 |
| `stepca/README.md` | 新規。Secret と取り出し物 |
| `forgejo/forgejo.yaml` | `SSH_DOMAIN` を `git-ssh.kigawa.net` に変更、principal 許可、CA 公開鍵の env を追加 |
| `forgejo/ssh-service.yaml` | MetalLB の VIP を `10.0.0.63` に固定 |

`infra` リポジトリ(ブランチ `wt/forgejo-oidc-ssh`):

| ファイル | 変更 |
|---|---|
| `hardware/dns/records.yaml` | `ca` と `git-ssh` の内部 A レコード(公開レコードは作らない) |
| `hardware/zones/kigawa.net.zone` | `scripts/gen-dns.py` の生成物(自動更新) |
| `platform/stepca/*` | 新規。Keycloak client `step-ca` の Terraform と step-ca のマニフェスト |
| `scripts/forgejo-{ssh-wrapper,renew,offline-setup}.py` | git 実行時の自動更新 |
| `docs/forgejo-oidc-ssh.md` | 本書 |

`kigawa-net-k8s` リポジトリ:

| ファイル | 変更 |
|---|---|
| `apps/platform-stepca-app.yml` | 新規。ArgoCD Application(project `platform`、path `stepca`) |

## 5. セットアップ手順

### 5.1 Keycloak client(Terraform)

`platform/stepca` モジュールで作る(realm `develop`)。

```sh
export BWS_ACCESS_TOKEN=...   # platform/run.sh が backend と admin password を BWS から取る
./platform/run.sh stepca init
./platform/run.sh stepca plan
./platform/run.sh stepca apply
```

作られる client:

| 項目 | 値 |
|---|---|
| Client ID | `step-ca` |
| Access type | CONFIDENTIAL |
| Standard flow | ON |
| Device Authorization Grant | ON(`step ssh login --console` 用) |
| Valid redirect URIs | `http://127.0.0.1:10000` |

secret は output から取る:

```sh
./platform/run.sh stepca output -raw client_secret | tr -d '\n' > /tmp/oidc-client-secret
```

手動で UI から作る場合も同じ値にする。ユーザーには email が入っていること(step-ca は email
claim を必須にする)。MFA は realm の authentication flow で強制する。

### 5.2 Secret と step-ca の適用

```sh
# パスワードは改行なしで作る
openssl rand -base64 32 | tr -d '\n' > /tmp/ca-password
./platform/run.sh stepca output -raw client_secret | tr -d '\n' > /tmp/oidc-client-secret

kubectl --context prod apply -f platform/stepca/namespace.yaml
kubectl --context prod -n platform-stepca create secret generic step-ca-secrets \
  --from-file=ca-password=/tmp/ca-password \
  --from-file=oidc-client-secret=/tmp/oidc-client-secret
kubectl --context prod apply -f platform/stepca/stepca.yaml

kubectl --context prod -n platform-stepca rollout status statefulset/step-ca

# 取り出し(控える)
kubectl --context prod -n platform-stepca exec step-ca-0 -- \
  step certificate fingerprint /home/step/certs/root_ca.crt
kubectl --context prod -n platform-stepca exec step-ca-0 -- \
  cat /home/step/certs/ssh_user_key.pub
```

初回の initContainer は `ca.json` が無いときだけ動く:

1. `step ca init --ssh`(root / intermediate / SSH user / SSH host の各鍵を生成し、CA パスワードで暗号化)
2. `step ca provisioner add keycloak --type OIDC --ssh`(Keycloak の discovery URL、`--domain kigawa.net`)

`ca.json` ができた後の再起動では何もしない。**PVC を消すと鍵が再生成され、Forgejo の信頼設定と
全ユーザーの証明書が無効になる。** 消さないこと。

### 5.3 Forgejo に CA 公開鍵を渡す

```sh
# 5.2 で取り出した公開鍵のファイルをそのまま使う(コメントを付け足さない)
kubectl --context prod -n platform-stepca exec step-ca-0 -- \
  cat /home/step/certs/ssh_user_key.pub > /tmp/stepca-user-ca.pub
kubectl --context prod -n platform-forgejo create secret generic stepca-ssh-user-ca \
  --from-file=user_ca.pub=/tmp/stepca-user-ca.pub

kubectl --context prod apply -f platform/forgejo/ssh-service.yaml
kubectl --context prod apply -f platform/forgejo/forgejo.yaml
kubectl --context prod -n platform-forgejo rollout status statefulset/forgejo
```

順序が重要。`forgejo.yaml` は Secret `stepca-ssh-user-ca` を参照するため、先に Secret を作る。
無いと Pod が `CreateContainerConfigError` で起動しない。

VIP の変更(`10.0.0.53` -> `10.0.0.63`)で、`10.0.0.53:22` を使っていた SSH 接続は切れる。
Web の HTTPS は別経路なので影響を受けない。

### 5.4 内部 DNS

`hardware/dns/records.yaml` に内部レコードとして追加し、`python3 scripts/gen-dns.py` で
`hardware/zones/kigawa.net.zone` を生成済み(公開 DNS の定義は増やさない)。ゾーンは
k8s1 / k8s2 / k8s4 の Knot が anycast(10.0.0.53)で配るので、3 台とも反映する:

```sh
cd infra
python3 scripts/gen-dns.py          # records.yaml を変えたとき
./hardware/run.sh k8s1 apply
./hardware/run.sh k8s2 apply
./hardware/run.sh k8s4 apply

dig +short @10.0.0.53 ca.kigawa.net        # 10.0.0.64
dig +short @10.0.0.53 git-ssh.kigawa.net   # 10.0.0.63
```

`*.kigawa.net` ワイルドカードより優先される。Cloudflare 側にはレコードを足さない。
外部からは引けない(意図どおり)。

### 5.5 ユーザー側

```sh
# 1) step CLI を入れる(例: Debian は smallstep の apt リポジトリ)
# 2) CA を pin する
step ca bootstrap --ca-url https://ca.kigawa.net \
  --fingerprint <5.2 で控えた fingerprint>

# 3) 証明書を取得して agent に入れる(--provisioner を明示)
step ssh login --provisioner keycloak account@kigawa.net

# 4) 確認
ssh-add -L | grep CERT
```

ブラウザを開けない端末(SSH 先のサーバーなど)では Device Flow を使う:

```sh
step ssh login --console --provisioner keycloak account@kigawa.net
```

表示された `https://user.kigawa.net/realms/develop/device?user_code=...` を**別端末**の
ブラウザで開いて承認する。Keycloak client の Device Authorization Grant は Terraform で
有効にしてある(ブラウザの Standard Flow は `127.0.0.1:10000` のコールバックが要るため、
ヘッドレスでは使えない)。

Forgejo 側で principal を登録する(初回だけ。この環境では `account@kigawa.net` を登録済み):

`https://git.kigawa.net/user/settings/keys` -> **Manage SSH Principals** -> `account@kigawa.net` を追加。

この環境の Keycloak / Forgejo の email は **`account@kigawa.net`**(`mail@kigawa.net` ではない)。
`step ssh login` に渡す email と、Forgejo に登録する principal を一致させる。

- principal は Keycloak の email と **完全一致** させる。
- Forgejo のメールが activated でないと追加に失敗する(`didn't match allowed principals`)。
  その場合は Settings -> Account -> Email Addresses で確認する。
- principal はグローバルで一意。別ユーザーが同じメールを持つと追加できない。

git の向き先:

```sh
# リポジトリごと
git remote set-url origin ssh://git@git-ssh.kigawa.net/kigawa-net/infra.git

# または、https を ssh に読み替える(全リポジトリ)
git config --global url."ssh://git@git-ssh.kigawa.net/".insteadOf "https://git.kigawa.net/"
```

`~/.ssh/config` は User だけでよい(鍵は agent の証明書が使われる):

```
Host git-ssh.kigawa.net
  User git
```

### 5.6 証明書の自動更新(ゼロタップ)

初回だけ Device Flow で **offline refresh token** を取得し、以降は git の SSH 実行時に
無言で証明書を更新する。refresh token が失効したときだけ Device Flow にフォールバックする。

```sh
install -m 0755 scripts/forgejo-ssh-wrapper.py ~/.local/bin/forgejo-ssh
install -m 0755 scripts/forgejo-renew.py ~/.local/bin/forgejo-renew
install -m 0755 scripts/forgejo-offline-setup.py ~/.local/bin/forgejo-offline-setup
git config --global core.sshCommand ~/.local/bin/forgejo-ssh

# ~/.ssh/config に追加
Host git-ssh.kigawa.net
  User git
  IdentityFile ~/.ssh/forgejo_step
  CertificateFile ~/.ssh/forgejo_step-cert.pub
  IdentitiesOnly yes

# 初回だけ: offline token を取得(スマホで1回承認)
~/.local/bin/forgejo-offline-setup

# 初回の証明書を発行
~/.local/bin/forgejo-renew
```

| ファイル | 内容 |
|---|---|
| `~/.step/forgejo-offline-token` | Keycloak の offline refresh token(0600) |
| `~/.step/forgejo-oidc-client-secret` | client `step-ca` の secret(0600) |
| `~/.ssh/forgejo_step{,-cert.pub}` | 更新される鍵と証明書 |

- git が SSH を呼ぶたびに `forgejo-ssh` が cert の残り時間を見る。有効ならそのまま `ssh`。
- 無い/10分以内に切れるなら `forgejo-renew` が refresh token → ID token →
  `step ssh certificate --token` で無言更新する(鍵は `--no-password --insecure` で暗号化しない。0600)。
- refresh token が無効(`invalid_grant`)なら `step ssh certificate --console` の Device Flow に
  フォールバックする。
- Forgejo 以外のホスト(`git@github.com` など)はそのまま `ssh` に渡す。
- 環境変数: `FORGEJO_SSH_PRINCIPAL`、`FORGEJO_SSH_MIN_VALID`(600)、
  `FORGEJO_SSH_FORCE_RENEW=1`(テスト用)。
- offline token は長寿命。端末を失ったら Keycloak のオフラインセッションを削除し、
  `~/.step/forgejo-offline-token` を消す。次回の git で Device Flow に戻る。

## 6. 動作確認

```sh
# 認証(Forgejo がユーザーを返す)
ssh -T git@git-ssh.kigawa.net

# clone / push
git clone ssh://git@git-ssh.kigawa.net/kigawa-net/infra.git /tmp/forgejo-ssh-test
cd /tmp/forgejo-ssh-test && git commit --allow-empty -m test && git push
```

Forgejo 側で失敗したときはログを見る:

```sh
kubectl --context prod -n platform-forgejo logs forgejo-0 --tail=100 | grep -i principal
```

よくあるエラー:

| 症状 | 原因 |
|---|---|
| `Unknown Principal` | principal 未登録、または email の不一致 |
| `didn't match allowed principals` | Forgejo のメールが未 activated、または許可が `email` でない |
| `Permission denied (publickey)` | agent に証明書が無い(`step ssh login` をやり直す)、または `SSH_AUTH_SOCK` が違う |
| `Connection refused` / timeout | 内部 DNS が引けていない、WireGuard 外、VIP が .63 でない |
| `step ssh login` で OIDC エラー | Keycloak の redirect URI、email claim、`--domain kigawa.net` を確認 |

**手動で `step ssh certificate` を試すときの落とし穴**: provisioner(JWK)のパスワードは
`--provisioner-password-file` に渡す。`--password-file` は **新しく作る秘密鍵** の暗号化
パスワードで、agent に入れずに `ssh -i` で使うと署名できず
`Permission denied (publickey)` になる(2026-12-02 の切り分け)。`step ssh login` は鍵を
agent に入れるので、この問題は起きない。

OIDC のトークンを確認する:

```sh
step oauth --oidc --bare --provider https://user.kigawa.net/realms/develop/.well-known/openid-configuration \
  --client-id step-ca --client-secret <secret> --listen :10000 \
  | step crypto jwt inspect --insecure
```

## 7. 既知の問題: MetalLB が DNS VIP を掴む

`main-pool` は `10.0.0.50-10.0.0.99` で、**DNS VIP の `10.0.0.53` を含む**。
2026-12-02 時点で `forgejo-ssh` が自動割当で `10.0.0.53` を保持していた
(`*.kigawa.net` の DNS と衝突)。2026-12-02 に `10.0.0.63` へ固定して解消した
(`forgejo-ssh` の EXTERNAL-IP が `10.0.0.63` になったことを確認済み)。

恒久対策として MetalLB の pool を分割し、`.53` を除外した。管理元は
`kigawa01/k8s-system` の `metallb/`(ArgoCD Application `metallb-system`)。
2026-12-02 に PR #1 でマージし、live の `main-pool` が以下の範囲になっていることを確認済み:

```yaml
spec:
  addresses:
    - 10.0.0.50-10.0.0.52
    - 10.0.0.54-10.0.0.99
    - 10.0.0.240-10.0.0.249
```

既存 Service の IP は変わらない(pool の変更は新規割当にだけ効く)。

## 8. 運用

### 証明書の更新

SSH ユーザー証明書は renew できない。既定 16h なので、毎日 `step ssh login --provisioner keycloak <email>`
を実行する(ラップトップはログイン時や systemd user timer でよい)。Keycloak の SSO cookie が
残っていれば、ブラウザは開くがパスワード入力は不要。

### 失効

- ユーザーを止める: Forgejo の principal を削除する、またはアカウントを無効化する。
  既に発行済みの証明書は最大 16h 有効(Forgejo は CRL を見ない)。
- 端末を失った: principal を削除し、必要なら Keycloak のセッションを切る。
- CA 鍵を失った/漏れた: step-ca を再初期化し、Forgejo の `stepca-ssh-user-ca` を差し替える。
  全員が再ログインになる。

### バックアップ

`/home/step` の `config/`、`certs/`、`secrets/`、`db/` を PVC スナップショット + restic の
対象にする。CA パスワードは OpenBao / Bitwarden Secrets Manager に置く(Secret と同じ値を二重管理しない)。
`docs/forgejo-design.md` の Phase 5(別拠点バックアップ)に相乗りする。

### 監視

`/health` は CA の TLS 検証が要るため、外形監視は TCP 443 と
`step ca health --ca-url https://ca.kigawa.net --root <root.crt>` を runner から実行する形にする。

## 9. リスク

| リスク | 影響 | 対応 |
|---|---|---|
| CA の root 鍵が漏れる | 任意のメール principal の証明書を作れる = Forgejo の任意ユーザーになりすませる | PVC と Secret の RBAC を絞る。不要になったら CA を作り直す。root のオフライン化は将来の選択肢 |
| Keycloak realm `develop` のユーザー | そのユーザーは自分のメール principal を登録でき、許可されたリポジトリにアクセスできる | realm のユーザーと MFA を管理する。必要なら `--domain` と Forgejo の org 権限で絞る |
| 16h の再ログイン | 毎日ブラウザが開く | systemd timer + Keycloak SSO。頻度が問題なら寿命を延ばす(最大 24h など) |
| 内部 DNS / WireGuard 依存 | 外から git-ssh と ca に届かない | 設計どおり(D-14)。HTTPS + token を緊急時の代替にする |
| PVC 消失 | 全証明書が無効、再初期化が必要 | PVC を消さない。バックアップと復元手順を用意する |

## 10. ロールバック

1. `forgejo/forgejo.yaml` から `FORGEJO__server__SSH_TRUSTED_USER_CA_KEYS` と
   `SSH_AUTHORIZED_PRINCIPALS_ALLOW` を外し、`SSH_DOMAIN` を `git.kigawa.net` に戻して apply。
2. `kubectl -n platform-forgejo delete secret stepca-ssh-user-ca`
3. `kubectl -n platform-stepca delete -f platform/stepca/stepca.yaml`(namespace と PVC は残す)
4. ゾーンから `ca` / `git-ssh` を外して apply。
5. クライアントは `git remote set-url origin https://git.kigawa.net/...` に戻す。

既存の SSH 公開鍵とアクセストークンはこの変更で消していないので、すぐ元の運用に戻せる。
