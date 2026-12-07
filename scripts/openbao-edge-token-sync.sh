#!/usr/bin/env bash
# OpenBao の入口用 Cloudflare API トークンを、Terraform の output から BWS に保存する
# (kigawa-net/infra#469「token 作成の自動化」)。
#
# 使い方:
#   export BWS_ACCESS_TOKEN=$(cat ~/.bws_token)        # 未設定なら ~/.bws_token を読む
#   ./hardware/run.sh cloudflare apply                  # openbao-edge-terraform を作る
#   ./scripts/openbao-edge-token-sync.sh               # BWS に保存して ID を出力(初回は作る)
#   ./scripts/openbao-edge-token-sync.sh <secret_id>   # 既存の secret を更新(ローテ用)
#
# 出力は secret の ID だけで、トークンの値は出さない(ログ・argv にも出さない)。
# この ID を hardware/cloudflare/variables.tf の
# `openbao_edge_api_token_bitwarden_id` の既定値に書いて、次の apply で
# Tunnel / Access のリソースを有効にする。
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
secret_id=${1:-}

# bws は PATH が無いことがある(r2-token-sync.sh と同じ扱い)
if command -v bws >/dev/null 2>&1; then
  bws=$(command -v bws)
else
  bws=""
  for c in "$HOME/.local/bin/bws" /usr/local/bin/bws; do
    if [ -x "$c" ]; then
      bws=$c
      break
    fi
  done
fi
if [ -z "$bws" ]; then
  echo "openbao-edge-token-sync: bws が見つからない" >&2
  exit 1
fi

if [ -z "${BWS_ACCESS_TOKEN:-}" ] && [ -f "$HOME/.bws_token" ]; then
  BWS_ACCESS_TOKEN=$(cat "$HOME/.bws_token")
  export BWS_ACCESS_TOKEN
fi
if [ -z "${BWS_ACCESS_TOKEN:-}" ]; then
  echo "openbao-edge-token-sync: BWS_ACCESS_TOKEN が無い(例: export BWS_ACCESS_TOKEN=\$(cat ~/.bws_token))" >&2
  exit 1
fi

# トークンの値はここでのみ持ち、argv にもログにも出さない
# (backend の初期化がまだならここで行う。AWS の鍵は run.sh が BWS から取る)
"$here/hardware/run.sh" cloudflare init -input=false -no-color >/dev/null
token=$("$here/hardware/run.sh" cloudflare output -raw openbao_edge_api_token)
if [ -z "$token" ] || [ "$token" = "null" ]; then
  echo "openbao-edge-token-sync: output openbao_edge_api_token が空。先に hardware/cloudflare を apply したか?" >&2
  exit 1
fi

if [ -n "$secret_id" ]; then
  "$bws" secret edit "$secret_id" --value "$token" --output none
  echo "ok: BWS の secret $secret_id を更新した"
  echo "$secret_id"
else
  # 既存の CF トークンと同じプロジェクトに置く(kigawa-net-terraform-cloudflare の project)
  project_id=${OPENBAO_EDGE_BWS_PROJECT_ID:-3f39dcb2-4e04-4c80-bcc4-b3e100e4e27a}
  out=$("$bws" secret create openbao-edge-cloudflare "$token" "$project_id" --output json)
  new_id=$(printf '%s' "$out" | jq -r .id)
  echo "ok: BWS に secret を作った"
  echo "$new_id"
fi
