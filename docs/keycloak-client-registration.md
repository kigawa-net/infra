# Keycloak の Client Registration Policy(Allowed Client Scopes)の確認

issue #270。realm `kigawa-net` の Client Registration Policy は、Terraform provider(v4.4.0)にリソースが無いため IaC 管理外で、Admin REST API / UI から手動で設定している。ここでは、期待する状態と、drift を読み取りだけで検出する方法をまとめる。

## 期待する状態

realm `kigawa-net` のコンポーネント 2 件。

| subType | component id | config |
|---|---|---|
| `authenticated` | `df710232-d377-4543-8574-ff360ffc4c4c` | `allow-default-scopes: ["true"]`、`allowed-client-scopes: ["mcp:admin-panel"]` |
| `anonymous` | `8ed0549a-78e9-4261-89c6-144621dc3378` | 同上 |

- `mcp:admin-panel` は、admin-panel の MCP OAuth(dynamic client registration)で必要。
- `openid` スコープが同じポリシーで弾かれる件は、変更前からの既存の挙動で、この設定とは無関係。

## drift の確認(読み取りのみ)

```bash
# パスワードを聞かれる(画面には出ない)。環境変数で渡してもよい。
KEYCLOAK_URL=https://user.kigawa.net \
  bash scripts/check-keycloak-client-registration.sh
```

- 一致: `OK: Client Registration Policy は期待どおりです`、終了コード 0。
- drift: どのコンポーネントの何が違うかを出して、終了コード 1。
- ログイン失敗など: 終了コード 2。

スクリプトは `admin-cli`(master realm)で token を取り、`/admin/realms/kigawa-net/components/<id>` を読むだけ。**パスワードは標準入力から curl に渡し、argv・ログに出さない**。

## 修正の手順

UI を使う場合:

1. `https://user.kigawa.net/admin/` → realm `kigawa-net` → **Realm settings** → **Client registration** → **Client registration policies**。
2. `Allowed Client Scopes` のポリシーを開き、`mcp:admin-panel` を許可リストに追加する(`Allow Default Scopes` は有効のまま)。
3. 上のスクリプトで再確認する。

`kcadm.sh` を使う場合(パスワードは対話で入力し、argv に置かない):

```bash
kcadm.sh config credentials \
  --server https://user.kigawa.net --realm master --user admin
kcadm.sh update components/df710232-d377-4543-8574-ff360ffc4c4c \
  -r kigawa-net -s 'config."allowed-client-scopes"=["mcp:admin-panel"]'
kcadm.sh update components/8ed0549a-78e9-4261-89c6-144621dc3378 \
  -r kigawa-net -s 'config."allowed-client-scopes"=["mcp:admin-panel"]'
```

## なぜ IaC にできないか

- terraform-provider-keycloak v4.4.0 に client registration policy のリソースが無い。
- realm 自体が Terraform 管理外(Keycloak Operator の `Keycloak` CR で Pod だけを管理し、`KeycloakRealm` CR は未使用)。
- 選択肢は、(a) realm を Terraform 化する(影響大)、(b) `KeycloakRealm` CR で表現できるか確認する、(c) 運用手順 + drift 検出で運用する、(d) provider にコントリビュートする。

現状は (c)。`scripts/check-keycloak-client-registration.sh` を定期実行または CI に入れられるようになれば、変更の巻き戻りに気づける。IaC 化する場合は #270 で方針を決める。

## 関連

- kigawa-net/infra #270、#268
- kigawa-net/admin-panel #183
