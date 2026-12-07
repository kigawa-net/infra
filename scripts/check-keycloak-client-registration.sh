#!/usr/bin/env bash
# Keycloak の Client Registration Policy(Allowed Client Scopes)の drift を、読み取りだけで確認する。
# issue #270。IaC のリソースが無いため、少なくとも手動変更の漏れ・巻き戻りを検出できるようにする。
#
# 使い方:
#   KEYCLOAK_URL=https://user.kigawa.net KEYCLOAK_ADMIN_PASSWORD=... bash scripts/check-keycloak-client-registration.sh
#   または、パスワードを聞かれてから入力する(画面には出ない)。
#
# 終了コード: 0=一致、1=drift、2=ログイン/取得の失敗。
# パスワード・token は、引数・ログに出さない。
set -Eeuo pipefail

kc_url=${KEYCLOAK_URL:-https://user.kigawa.net}
realm=${KEYCLOAK_REALM:-kigawa-net}
scope=${EXPECTED_CLIENT_SCOPE:-mcp:admin-panel}

# realm kigawa-net の Client Registration Policy(subType: authenticated / anonymous)
# の component id。realm を作り直すと変わるので、そのときは更新する。
readonly authenticated_id=df710232-d377-4543-8574-ff360ffc4c4c
readonly anonymous_id=8ed0549a-78e9-4261-89c6-144621dc3378

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  sed -n '2,13p' "$0"
  exit 0
fi

if [ -n "${KEYCLOAK_ADMIN_PASSWORD:-}" ]; then
  pw=$KEYCLOAK_ADMIN_PASSWORD
else
  read -rsp 'Keycloak admin password: ' pw
  echo
fi
[ -n "$pw" ] || { echo 'パスワードが空です' >&2; exit 2; }

# password は --data-urlencode の @- で標準入力から渡す(argv に出さない)。
token=$(printf '%s' "$pw" | curl -fsS -X POST \
  "$kc_url/realms/master/protocol/openid-connect/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'client_id=admin-cli' \
  --data-urlencode 'username=admin' \
  --data-urlencode 'grant_type=password' \
  --data-urlencode 'password@-' | jq -r '.access_token // empty')
unset pw
[ -n "$token" ] || { echo 'Keycloak のログインに失敗しました' >&2; exit 2; }

fail=0
for kind in authenticated anonymous; do
  case "$kind" in
    authenticated) id=$authenticated_id ;;
    anonymous) id=$anonymous_id ;;
  esac

  body=$(curl -fsS -H "Authorization: Bearer $token" \
    "$kc_url/admin/realms/$realm/components/$id") || {
    echo "NG: $kind ($id) を取得できません" >&2
    fail=1
    continue
  }

  scopes=$(jq -r '.config["allowed-client-scopes"] // [] | .[]' <<<"$body")
  if grep -qx -- "$scope" <<<"$scopes"; then
    echo "ok: $kind は $scope を許可"
  else
    echo "NG: $kind は $scope を許可していません(現在: $(tr '\n' ' ' <<<"$scopes"))" >&2
    fail=1
  fi

  allow_default=$(jq -r '.config["allow-default-scopes"] // [] | .[0] // "false"' <<<"$body")
  if [ "$allow_default" = "true" ]; then
    echo "ok: $kind は allow-default-scopes=true"
  else
    echo "NG: $kind の allow-default-scopes が true ではありません" >&2
    fail=1
  fi
done

unset token
if [ "$fail" -eq 0 ]; then
  echo 'OK: Client Registration Policy は期待どおりです'
else
  echo 'drift があります。docs/keycloak-client-registration.md の手順で修正してください' >&2
  exit 1
fi
