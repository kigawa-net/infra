#!/usr/bin/env bash
# realm develop の匿名クライアント登録（DCR）ポリシーの Trusted Hosts を設定する。
#
#   export BWS_ACCESS_TOKEN=...
#   ./platform/opencode/dcr-trusted-hosts.sh
#
# 背景(2026-12-19):
#   Claude などの MCP クライアントは動的クライアント登録（DCR）でクライアントを作る。
#   realm の匿名登録ポリシー「Trusted Hosts」が既定のままだと全員が拒否され、
#   Keycloak は 403 "Policy 'Trusted Hosts' rejected request... Host not trusted" を返す
#   （Claude 側には「アプリ設定の一部が受け付けられませんでした」という generic な拒否で見える）。
#
#   Keycloak provider v4 には client-registration-policy のリソースが無く、provider 5.x への
#   頼み増は既存 state への影響が読めないため、Admin REST を直接叩く。GET で現在の匿名
#   ポリシー一覧を取り、trusted-hosts の config だけ置き換えて PUT する。他の匿名ポリシー
#   （consent-required / max-clients など）は壊さない。冪等で再実行できる。
#
# 許可するホスト:
#   user.kigawa.net  — 登録リクエストの宛先
#   claude.ai        — Claude のコールバック URL
#   localhost / 127.0.0.1 — デスクトップ系クライアントのループバックコールバック
#   *.kigawa.net     — 自前ホスト
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE:-$0}")" && pwd)
# shellcheck source=../lib/bws-retry.sh
source "$here/../../lib/bws-retry.sh"
: "${BWS_ACCESS_TOKEN:?BWS_ACCESS_TOKEN を設定してください}"

base=${KEYCLOAK_URL:-https://user.kigawa.net}
realm=${KEYCLOAK_REALM:-develop}
# Keycloak admin のパスワード。run.sh が TF_VAR_keycloak_admin_password に使うのと同じ secret。
password=$(bws_get_value e38ac3a1-1988-44a4-8421-b47000d79995)

token=$(curl -fsS "$base/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli -d username=admin \
  --data-urlencode "password=$password" \
  | python3 -c 'import json, sys; print(json.load(sys.stdin)["access_token"])')

policies=$(curl -fsS -H "Authorization: Bearer $token" \
  "$base/admin/realms/$realm/client-registration-policy/anonymous")

new=$(python3 - "$policies" <<'PYEOF'
import json, sys

policies = json.loads(sys.argv[1])
config = {
    "trusted-hosts": ["user.kigawa.net", "claude.ai", "localhost", "127.0.0.1", "*.kigawa.net"],
    "host-sending-registration-request-must-match": ["true"],
    "client-uris-must-match": ["true"],
}
found = False
for policy in policies:
    if policy.get("providerId") == "trusted-hosts":
        policy["config"] = config
        found = True
if not found:
    policies.append({"providerId": "trusted-hosts", "config": config})
print(json.dumps(policies))
PYEOF
)

curl -fsS -X PUT -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
  -d "$new" "$base/admin/realms/$realm/client-registration-policy/anonymous" >/dev/null

echo "trusted-hosts を更新しました: realm=$realm hosts=user.kigawa.net,claude.ai,localhost,127.0.0.1,*.kigawa.net"
