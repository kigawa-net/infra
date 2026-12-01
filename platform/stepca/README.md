# platform/stepca

step-ca 用の Keycloak クライアント(realm `develop`)。

- `step-ca` — CONFIDENTIAL。Standard Flow(Authorization Code)のみ。
- redirect URI は `http://127.0.0.1:10000`(step CLI のローカルコールバック)。
- step-ca はこのクライアントで ID token を受け取り、SSH ユーザー証明書を発行する。

## 適用(人が実行する)

`BWS_ACCESS_TOKEN` を設定してから実行する。

```bash
./platform/run.sh stepca init
./platform/run.sh stepca plan
./platform/run.sh stepca apply
```

CI(`terraform.yml`)も `platform/**` の変更でこのモジュールを plan する。

## 前提

- Keycloak の `develop` realm が存在すること(このモジュールは realm を作らない)
- `email` などの標準 client scope が realm にあること
- MFA は realm の authentication flow で強制する

## client secret の取り出し

```bash
./platform/run.sh stepca output -raw client_secret
```

これを `platform-stepca/step-ca-secrets` の `oidc-client-secret` に入れる。
手順は `infra/docs/forgejo-oidc-ssh.md`。
