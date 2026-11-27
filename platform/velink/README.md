# platform/velink

velink 用の Keycloak クライアント(realm `develop`)。

- `velink` — BEARER-ONLY。aud の値にだけ使う(oauth2-proxy の `extraAudiences: [velink]`)
- `velink-desktop` — PUBLIC(secret なし)。Device Authorization Grant のみ
- `velink-audience` client scope — access token の aud に `velink` を足す。`velink-desktop` の default scope
- `offline_access` — `velink-desktop` の optional scope(`scope=openid offline_access` を要求したときだけ有効)

## 適用(人が実行する)

`BWS_ACCESS_TOKEN` を設定してから実行する。

```bash
./platform/run.sh velink init
./platform/run.sh velink plan
./platform/run.sh velink apply
```

CI(`terraform.yml`)も `platform/**` の変更でこのモジュールを plan する。

## 前提

- Keycloak の `develop` realm が存在すること(このモジュールは realm を作らない)
- `profile` / `email` / `roles` / `web-origins` / `offline_access` の client scope が realm にあること(Keycloak 標準)
- provider は `mrparkers/keycloak` 4.4.0 の `oauth2_device_authorization_grant_enabled` を使う
