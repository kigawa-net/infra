#!/usr/bin/env bash
# Cloudflare の全ゾーン・全レコードを棚卸しする(設計書 Phase 0)。
#
# 使い方:
#   BWS_ACCESS_TOKEN=... scripts/inventory-dns.sh            # Markdown
#   CLOUDFLARE_API_TOKEN=... scripts/inventory-dns.sh --tsv  # TSV
#   scripts/inventory-dns.sh --zone kigawa.net                # ゾーンを絞る
#   scripts/inventory-dns.sh --include-acme                   # ACME challenge も含める
#   scripts/inventory-dns.sh > /tmp/inventory.md
#
# ACME(DNS-01)の _acme-challenge.* は既定で除外する(一時レコードで、
# Terraform 管理の対象外。設計書 4.2 参照)。
#
# 認証:
#   CLOUDFLARE_API_TOKEN があればそれを使う。無ければ BWS_ACCESS_TOKEN と
#   lib/bws-retry.sh の bws_get_value で Bitwarden から取得する
#   (hardware/cloudflare/variables.tf の api_token_bitwarden_id と同じ ID)。
#   必要な権限: Zone:Read + DNS:Read(書き込みは不要)。
#
# 出力にはレコードの内容(DKIM の公開鍵・SPF など)を含むが、トークンや
# パスワードは含めない。docs/domain-inventory.md に貼ってよい。
#
# 依存: curl, jq

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# テスト用に差し替えられる(既定は本番 API)。
CF_API="${CF_API_BASE:-https://api.cloudflare.com/client/v4}"
TOKEN_BWS_ID="2ca12501-85e3-4b5b-a4e7-b4a201031365" # hardware/cloudflare/variables.tf
FORMAT="markdown"
ZONE_FILTER=""
INCLUDE_ACME=0

usage() {
  sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
  case "$1" in
    --tsv) FORMAT="tsv" ;;
    --include-acme) INCLUDE_ACME=1 ;;
    --zone)
      ZONE_FILTER="${2:?--zone にはゾーン名を指定する}"
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      printf 'unknown argument: %s\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

command -v curl >/dev/null 2>&1 || { printf 'curl が見つかりません\n' >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { printf 'jq が見つかりません\n' >&2; exit 1; }

get_token() {
  if [ -n "${CLOUDFLARE_API_TOKEN:-}" ]; then
    printf '%s' "$CLOUDFLARE_API_TOKEN"
    return 0
  fi
  # shellcheck source=lib/bws-retry.sh
  source "$REPO_ROOT/lib/bws-retry.sh"
  bws_get_value "$TOKEN_BWS_ID"
}

token=$(get_token) || {
  printf 'Cloudflare API トークンを取得できませんでした(CLOUDFLARE_API_TOKEN か BWS_ACCESS_TOKEN を設定する)\n' >&2
  exit 1
}
[ -n "$token" ] || { printf 'Cloudflare API トークンが空です\n' >&2; exit 1; }

# URL に page パラメータを付ける(既に ? があれば &)。
with_page() {
  local url="$1" page="$2"
  case "$url" in
    *\?*) printf '%s&page=%s' "$url" "$page" ;;
    *) printf '%s?page=%s' "$url" "$page" ;;
  esac
}

# Cloudflare API を 1 ページずつ読み、result の各要素を 1 行 JSON で出す。
cf_get_all() {
  local url="$1" page=1 total=1 resp
  while [ "$page" -le "$total" ]; do
    resp=$(curl -fsS --retry 3 --retry-all-errors --max-time 30 \
      -H "Authorization: Bearer $token" \
      "$(with_page "$url" "$page")")
    if ! jq -e '.success == true' <<<"$resp" >/dev/null 2>&1; then
      printf 'Cloudflare API エラー: %s\n' "$(jq -c '.errors // .' <<<"$resp" 2>/dev/null || printf '%s' "$resp")" >&2
      return 1
    fi
    jq -c '.result[]' <<<"$resp"
    total=$(jq -r '.result_info.total_pages // 1' <<<"$resp")
    page=$((page + 1))
  done
}

# Markdown テーブルのセル内で | をエスケープする。
md_escape() {
  printf '%s' "$1" | sed 's/|/\\|/g'
}

if [ "$FORMAT" = "markdown" ]; then
  printf '# Cloudflare ドメイン棚卸し\n\n'
  printf '生成: `scripts/inventory-dns.sh` (UTC %s)\n\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '> レコード内容を含む。トークン・更新用パスワードは含まない。\n'
  printf '> 使用したトークンが見えるゾーンのみを対象とする（見えないゾーンの有無は別途確認する）。\n'
  printf '> ACME(DNS-01)の `_acme-challenge.*` は既定で除外（`--include-acme` で含める）。\n\n'
  printf '## ゾーン一覧\n\n'
  printf '| zone | zone_id | status | paused | account |\n'
  printf '| --- | --- | --- | --- | --- |\n'
fi

zones_json=$(cf_get_all "$CF_API/zones?per_page=50") || exit 1

if [ -n "$ZONE_FILTER" ]; then
  zones_json=$(jq -c --arg z "$ZONE_FILTER" 'select(.name == $z)' <<<"$zones_json")
fi

[ -n "$zones_json" ] || { printf '対象ゾーンがありません\n' >&2; exit 1; }

while IFS= read -r zone; do
  [ -n "$zone" ] || continue
  zid=$(jq -r '.id' <<<"$zone")
  zname=$(jq -r '.name' <<<"$zone")
  zstatus=$(jq -r '.status' <<<"$zone")
  zpaused=$(jq -r '(.paused // false) | tostring' <<<"$zone")
  zaccount=$(jq -r '.account.name // ""' <<<"$zone")

  if [ "$FORMAT" = "markdown" ]; then
    printf '| %s | `%s` | %s | %s | %s |\n' "$zname" "$zid" "$zstatus" "$zpaused" "$zaccount"
  else
    printf 'ZONE\t%s\t%s\t%s\t%s\t%s\n' "$zname" "$zid" "$zstatus" "$zpaused" "$zaccount"
  fi
done <<<"$zones_json"

[ "$FORMAT" = "markdown" ] && printf '\n'

while IFS= read -r zone; do
  [ -n "$zone" ] || continue
  zid=$(jq -r '.id' <<<"$zone")
  zname=$(jq -r '.name' <<<"$zone")

  records=$(cf_get_all "$CF_API/zones/${zid}/dns_records?per_page=100") || exit 1

  if [ "$FORMAT" = "markdown" ]; then
    printf '## %s\n\n' "$zname"
    printf '| name | type | content | proxied | ttl | priority | comment |\n'
    printf '| --- | --- | --- | --- | --- | --- | --- |\n'
  fi

  record_count=0
  acme_skipped=0
  while IFS= read -r rec; do
    [ -n "$rec" ] || continue
    rname=$(jq -r '.name' <<<"$rec")
    rtype=$(jq -r '.type' <<<"$rec")

    if [ "$INCLUDE_ACME" -eq 0 ] && [ "$rtype" = "TXT" ] && [[ "$rname" == _acme-challenge.* ]]; then
      acme_skipped=$((acme_skipped + 1))
      continue
    fi

    record_count=$((record_count + 1))
    rcontent=$(jq -r '.content' <<<"$rec")
    rproxied=$(jq -r '(.proxied // false) | tostring' <<<"$rec")
    rttl=$(jq -r '.ttl' <<<"$rec")
    rpriority=$(jq -r 'if .priority == null then "" else (.priority | tostring) end' <<<"$rec")
    rcomment=$(jq -r '.comment // ""' <<<"$rec")

    if [ "$FORMAT" = "markdown" ]; then
      printf '| %s | %s | %s | %s | %s | %s | %s |\n' \
        "$(md_escape "$rname")" "$(md_escape "$rtype")" "$(md_escape "$rcontent")" \
        "$rproxied" "$rttl" "$rpriority" "$(md_escape "$rcomment")"
    else
      printf 'RECORD\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$zname" "$rname" "$rtype" "$rcontent" "$rproxied" "$rttl" "$rpriority" "$rcomment"
    fi
  done <<<"$records"

  if [ "$FORMAT" = "markdown" ]; then
    printf '\n合計: %d レコード' "$record_count"
    if [ "$acme_skipped" -gt 0 ]; then
      printf '（ACME challenge %d 件を除外）' "$acme_skipped"
    fi
    printf '\n\n'
  else
    printf 'COUNT\t%s\t%d\n' "$zname" "$record_count"
    if [ "$acme_skipped" -gt 0 ]; then
      printf 'SKIPPED_ACME\t%s\t%d\n' "$zname" "$acme_skipped"
    fi
  fi
done <<<"$zones_json"
