#!/bin/bash
# OpenBao が Sealed で起動したとき、ローカルの unseal 鍵で自動的に unseal する。
# 手動 unseal 運用(Shamir)のまま、再起動で止まらないようにするためのもの。
# 設計: docs/openbao-auto-unseal.md
#
# 鍵は /etc/openbao/auto-unseal/keys.d/(0600 root)に置く。このスクリプトは鍵を出力しない
# (標準入力経由で API に渡し、argv・環境変数・ログに載せない)。
# 意図的に封をしたいときは、/etc/openbao/auto-unseal.disabled を作る(kill switch)。
set -euo pipefail
export PATH="${PATH:+$PATH:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

fqdn="${FQDN:?FQDN が未設定}"
port="${BAO_PORT:-8200}"
key_dir="${KEY_DIR:-/etc/openbao/auto-unseal/keys.d}"
disable_file="${DISABLE_FILE:-/etc/openbao/auto-unseal.disabled}"
wait_seconds="${WAIT_SECONDS:-120}"
api="https://$fqdn:$port"

log() { echo "openbao-auto-unseal: $*"; }

compact() { printf '%s' "$1" | tr -d ' \n\r\t'; }

seal_status() {
  curl -fsS --max-time 5 --resolve "$fqdn:$port:127.0.0.1" "$api/v1/sys/seal-status"
}

if [ -e "$disable_file" ]; then
  log "無効化ファイル($disable_file)があるため何もしない"
  exit 0
fi

status=""
deadline=$((SECONDS + wait_seconds))
while :; do
  if status=$(seal_status 2>/dev/null); then break; fi
  if [ "$SECONDS" -ge "$deadline" ]; then
    log "OpenBao に接続できないため中止する(${wait_seconds} 秒待った)"
    exit 1
  fi
  sleep 3
done

case "$(compact "$status")" in
  *'"initialized":false'*) log "未初期化のため何もしない"; exit 0 ;;
  *'"sealed":false'*)      log "すでに unsealed"; exit 0 ;;
  *'"sealed":true'*)       ;;
  *) log "seal-status を解釈できない"; exit 1 ;;
esac

shopt -s nullglob
keys=("$key_dir"/*.txt)
if [ "${#keys[@]}" -eq 0 ]; then
  log "unseal 鍵が無い($key_dir)。手動で unseal すること"
  exit 1
fi

used=0
for f in "${keys[@]}"; do
  [ -s "$f" ] || continue
  # 鍵は標準入力から JSON に載せる(argv に載せない)
  if ! printf '{"key":"%s"}' "$(tr -d '\r\n' < "$f")" |
    curl -fsS --max-time 10 --resolve "$fqdn:$port:127.0.0.1" \
      -X PUT -H 'Content-Type: application/json' --data-binary @- \
      "$api/v1/sys/unseal" >/dev/null; then
    log "unseal の API 呼び出しに失敗した"
    exit 1
  fi
  used=$((used + 1))
  status=$(seal_status) || exit 1
  case "$(compact "$status")" in
    *'"sealed":false'*) log "unseal した(${used} 個目の鍵で完了)"; exit 0 ;;
  esac
done

log "unseal できなかった(鍵 ${used} 個を使用。しきい値に足りない可能性)"
exit 1
