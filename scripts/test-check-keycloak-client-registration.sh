#!/usr/bin/env bash
# scripts/check-keycloak-client-registration.sh のテスト。
# 実際の Keycloak には接続しない(fake の curl を使う)。
set -Eeuo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/check-keycloak-client-registration.sh"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

fakebin="$work/bin"
mkdir -p "$fakebin"
cat > "$fakebin/curl" <<'EOF'
#!/bin/bash
# 標準入力(パスワード)を読み切ってから返す
cat >/dev/null
mode=${FAKE_MODE:-ok}
case "$*" in
  *protocol/openid-connect/token*)
    if [ "$mode" = login-fail ]; then
      echo '{}'
    else
      echo '{"access_token":"fake-token"}'
    fi
    ;;
  *components/df710232-d377-4543-8574-ff360ffc4c4c*)
    echo '{"config":{"allowed-client-scopes":["mcp:admin-panel"],"allow-default-scopes":["true"]}}'
    ;;
  *components/8ed0549a-78e9-4261-89c6-144621dc3378*)
    if [ "$mode" = drift ]; then
      echo '{"config":{"allow-default-scopes":["true"]}}'
    else
      echo '{"config":{"allowed-client-scopes":["mcp:admin-panel"],"allow-default-scopes":["true"]}}'
    fi
    ;;
  *)
    echo "unexpected curl args: $*" >&2
    exit 22
    ;;
esac
EOF
chmod +x "$fakebin/curl"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "ok   - $1"; }
ng() { fail=$((fail + 1)); echo "FAIL - $1" >&2; }

run() {
  local mode=$1
  set +e
  out=$(env -i PATH="$fakebin:/usr/local/bin:/usr/bin:/bin" \
    HOME="$work" KEYCLOAK_ADMIN_PASSWORD=dummy FAKE_MODE="$mode" \
    bash "$script" 2>&1)
  rc=$?
  set -e
}

run ok
if [ "$rc" -eq 0 ] && grep -q '^OK:' <<<"$out"; then
  ok "一致するときは 0"
else
  ng "一致するときは 0 (rc=$rc)"
  printf '%s\n' "$out" | sed 's/^/   | /' >&2
fi

run drift
if [ "$rc" -eq 1 ] && grep -q '^NG:' <<<"$out" && grep -q 'drift' <<<"$out"; then
  ok "drift のときは 1"
else
  ng "drift のときは 1 (rc=$rc)"
  printf '%s\n' "$out" | sed 's/^/   | /' >&2
fi

run login-fail
if [ "$rc" -eq 2 ]; then
  ok "ログイン失敗は 2"
else
  ng "ログイン失敗は 2 (rc=$rc)"
fi

if ! grep -q 'dummy' <<<"$out"; then
  ok "パスワードを出力しない"
else
  ng "パスワードを出力しない"
fi

echo "---"
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
