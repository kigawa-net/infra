#!/usr/bin/env bash
# lib/secret-get.sh と scripts/migrate-secrets-to-openbao.sh のテスト。
# 偽の bws / bao を使うので Bitwarden / OpenBao には接続しない。
#   bash lib/test-secret-get.sh
set -u
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/store"

# 偽 bws: 値は SECRET-<uuid>。azuread の証明書だけ複数行(PEM 相当)にする。
# 実物の bws と同じく有効な JSON(改行は \n エスケープ)で返す。
# printf の format 解釈を避けるため %s で渡す。
cat > "$tmp/bin/bws" <<'EOF'
#!/usr/bin/env bash
if [ "$3" = "2e7def30-bdd2-4e94-8afc-b4cb002f433a" ]; then
  printf '%s' '{"value":"-----BEGIN CERT-----\nLINE2\nLINE3\n-----END CERT-----"}'
else
  echo "{\"value\":\"SECRET-$3\"}"
fi
EOF

# 偽 bao: $FAKE_STORE/<path の / を _ に>/<field> にファイルで保存。
# -mount / -field フラグを解釈する。token lookup と sys/mounts の read、
# kv metadata put にも応答する(ログに残す)。
cat > "$tmp/bin/bao" <<'EOF'
#!/usr/bin/env bash
S="${FAKE_STORE:?FAKE_STORE not set}"
if [ "$1" = token ]; then exit 0; fi
if [ "$1" = read ]; then echo '{"data":{"options":{"version":"2"}}}'; exit 0; fi
[ "$1" = kv ] || exit 1
shift; sub=$1; shift
if [ "$sub" = metadata ]; then echo "metadata $*" >> "$S/log"; exit 0; fi
field=""; path=""
kvs=""
for a in "$@"; do
  case "$a" in
    -field=*) field="${a#-field=}" ;;
    -mount=*) ;;
    *=@*) kvs="$kvs$a
" ;;
    *) path="$a" ;;
  esac
done
d=$(printf '%s' "$path" | tr / _)
case $sub in
  get)
    if [ -n "$field" ]; then
      [ -f "$S/$d/$field" ] && cat "$S/$d/$field" || exit 2
    else
      [ -d "$S/$d" ] || exit 2
    fi ;;
  put|patch)
    echo "$sub $path $(printf '%s' "$kvs" | cut -d= -f1 | tr '\n' ',' | sed 's/,$//')" >> "$S/log"
    mkdir -p "$S/$d"
    while IFS= read -r kv; do
      [ -n "$kv" ] || continue
      k=${kv%%=*}; f=${kv#*=}; f=${f#@}
      cp "$f" "$S/$d/$k"
    done <<< "$kvs" ;;
esac
EOF
chmod +x "$tmp/bin/bws" "$tmp/bin/bao"
export PATH="$tmp/bin:$PATH" FAKE_STORE="$tmp/store"

fail=0
check() { # check <name> <expected> <actual>
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: expected '$2' got '$3'"; fail=1; fi
}
csv="$repo/scripts/secrets-to-migrate.csv"
# 期待値は CSV から導く(ハードコードしない。CSV の差し替えに追従させる)
cf1=$(tail -n +2 "$csv" | head -1 | cut -d, -f1)
cf2=2ca12501-85e3-4b5b-a4e7-b4a201031365
n_rows=$(tail -n +2 "$csv" | grep -c .)
cf_cloudflare=$(grep -m1 'cloudflare-api' "$csv" | cut -d, -f1)

# migrate: dry-run は書き込まず、値を出力しない
out=$("$repo/scripts/migrate-secrets-to-openbao.sh" --dry-run "$csv" 2>&1); rc=$?
check "dry-run rc" 0 "$rc"
check "dry-run no writes" "" "$(ls "$tmp/store")"
check "dry-run no leak" 0 "$(printf '%s' "$out" | grep -c SECRET-)"

# execute: 全件書き込み(同一パスの重複は無い)
out=$("$repo/scripts/migrate-secrets-to-openbao.sh" --execute "$csv" 2>&1); rc=$?
check "execute rc" 0 "$rc"
check "execute no leak" 0 "$(printf '%s' "$out" | grep -c SECRET-)"
check "execute summary" "summary: execute=$n_rows skipped=0 failed=0" "$(printf '%s' "$out" | tail -1)"
check "value stored" "SECRET-$cf_cloudflare" "$(cat "$tmp/store/secret_infra_hardware_cloudflare-api/token")"

# 再実行は全スキップ(冪等)
out=$("$repo/scripts/migrate-secrets-to-openbao.sh" --execute "$csv" 2>&1)
check "idempotent" "summary: execute=0 skipped=$n_rows failed=0" "$(printf '%s' "$out" | tail -1)"

# 複数行の値(PEM 相当)が壊れずに入っている
# (コマンド置換で末尾改行は除去されるため wc -l は 3。内容のハッシュで突合する)
cert_uuid=2e7def30-bdd2-4e94-8afc-b4cb002f433a
cert_file="$tmp/store/secret_infra_platform_azuread-terraform/client_certificate"
check "multiline head" "-----BEGIN CERT-----" "$(head -1 "$cert_file")"
check "multiline tail" "-----END CERT-----" "$(tail -1 "$cert_file")"
check "multiline hash" "$(printf '%s' '-----BEGIN CERT-----
LINE2
LINE3
-----END CERT-----' | sha256sum | cut -d' ' -f1)" "$(sha256sum < "$cert_file" | cut -d' ' -f1)"
# 同一パスは 1 回の put/patch で書く(azuread-terraform は 2 field で 1 回)
check "single write per path" "1" "$(grep -c "secret/infra/platform/azuread-terraform" "$tmp/store/log")"
# metadata がパスごとに付く(7 パス)
check "metadata count" "7" "$(grep -c "^metadata " "$tmp/store/log")"
# 値の漏えいが無い(PEM の中身も出ない)
check "execute no cert leak" 0 "$(printf '%s' "$out" | grep -c "BEGIN CERT")"
# --only: 指定 UUID だけ処理する(既存なので SKIP 1 件)
out=$("$repo/scripts/migrate-secrets-to-openbao.sh" --execute "$csv" --only "$cf1" 2>&1); rc=$?
check "only rc" 0 "$rc"
check "only summary" "summary: execute=0 skipped=1 failed=0" "$(printf '%s' "$out" | tail -1)"

# secret_get_value
get() {
  SECRET_BACKEND=$1 bash -c "
    export PATH='$PATH'
    export FAKE_STORE='$FAKE_STORE'
    source '$repo/lib/secret-get.sh'
    secret_get_value $2
  " 2>/dev/null
}
check "backend bws" "SECRET-$cf1" "$(get bws $cf1)"
check "backend bao" "SECRET-$cf1" "$(get bao $cf1)"
check "backend bao-first (bao hit)" "SECRET-$cf1" "$(get bao-first $cf1)"
unmapped=00000000-0000-0000-0000-000000000000
check "backend bao-first fallback" "SECRET-$unmapped" "$(get bao-first $unmapped)"
get bao "$unmapped" >/dev/null; check "backend bao unmapped fails" 1 "$(bash -c "export PATH='$PATH'; export FAKE_STORE='$FAKE_STORE'; SECRET_BACKEND=bao bash -c \"export PATH='$PATH'; export FAKE_STORE='$FAKE_STORE'; source '$repo/lib/secret-get.sh'; secret_get_value $unmapped\" >/dev/null 2>&1; echo \$?" 2>&1)"
check "unknown backend fails" 1 "$(bash -c "export PATH='$PATH'; export FAKE_STORE='$FAKE_STORE'; SECRET_BACKEND=zzz bash -c \"export PATH='$PATH'; export FAKE_STORE='$FAKE_STORE'; source '$repo/lib/secret-get.sh'; secret_get_value $cf2\" >/dev/null 2>&1; echo \$?" 2>&1)"

exit $fail
