#!/usr/bin/env bash
# Bitwarden → OpenBao 移行スクリプト(設計 docs/bitwarden-to-openbao-migration.md §5)。
#
#   scripts/migrate-secrets-to-openbao.sh (--dry-run|--execute) <secrets.csv> [--only <uuid>]... [--map <file>] [--mount <name>]
#
# CSV 形式: uuid,kv_path,field (ヘッダ行 `uuid,...` と # 始まりの行は読み飛ばす)
#   kv_path は KV v2 の `secret/...` 形式(`bao kv` が data/ を補う)。
#   同じ kv_path が複数行あるとき(例: azuread-terraform の証明書+パスワード)は
#   1 回の put/patch でまとめて書く(片方だけ入った状態を作らない)。
#
# --dry-run : Bitwarden から値を取得できるか、OpenBao に既存かを確認する。何も書き込まない。
# --execute : OpenBao に無い項目だけ投入する。既存の同値は SKIP(冪等)。既存の差分は上書きしない。
# --only    : 指定 UUID だけ処理する(canary 用。複数回指定可)。
# --map     : CSV の別パス(既定は第2引数の secrets.csv)。
# --mount   : KV マウント名(既定 secret。metadata 付与と v1 検出に使う)。
# 秘密値は標準出力・標準エラーのどちらにも出さない。値の比較は SHA-256 で行う。
# (複数行の PEM も扱うため、値は一時ファイルに置き、変数にはハッシュだけを持つ)
# 必要な環境変数: BWS_ACCESS_TOKEN, BAO_ADDR, BAO_TOKEN
set -uo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/bws-retry.sh
source "$script_dir/../lib/bws-retry.sh"

usage() { echo "Usage: $0 (--dry-run|--execute) <secrets.csv> [--only <uuid>]... [--map <file>] [--mount <name>]" >&2; exit 2; }

[ $# -ge 2 ] || usage
mode="$1"; csv="$2"; shift 2
case "$mode" in --dry-run|--execute) ;; *) usage ;; esac
mount="secret"
only_list=""
while [ $# -gt 0 ]; do
  case "$1" in
    --only)  [ $# -ge 2 ] || usage; only_list="$only_list $2"; shift 2 ;;
    --map)   [ $# -ge 2 ] || usage; csv="$2"; shift 2 ;;
    --mount) [ $# -ge 2 ] || usage; mount="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -r "$csv" ] || { echo "CSV not readable: $csv" >&2; exit 2; }
command -v bao >/dev/null 2>&1 || { echo "bao CLI not found" >&2; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo "sha256sum not found" >&2; exit 2; }

sha256_stdin() { sha256sum | cut -d' ' -f1; }

is_selected() { # is_selected <uuid>: --only が無ければ常に真
  [ -z "$only_list" ] && return 0
  case "$only_list" in *" $1"*) return 0 ;; *) return 1 ;; esac
}

# 前提確認: token とマウントの KV バージョンを実測する(設計 §5.3-1)。
if ! bao token lookup >/dev/null 2>&1; then
  echo "FAIL  prerequisite: bao token lookup failed (BAO_ADDR/BAO_TOKEN を確認)" >&2
  exit 2
fi
is_v2=1
if kv_opts=$(bao read -format=json "sys/mounts/${mount}" 2>/dev/null | jq -r '.data.options.version // empty' 2>/dev/null); then
  if [ -n "$kv_opts" ] && [ "$kv_opts" != "2" ]; then
    echo "WARNING: mount $mount is KV v$kv_opts (v2 前提。metadata は付けない)" >&2
    is_v2=0
  fi
fi

n_ok=0; n_skip=0; n_fail=0

# 第1パス: CSV を読み、パスごとに uuid/field を集める(順序保持)。
# 行形式は uuid|path|field(uuid・パス・field に | は現れない)。
paths=""       # LF 区切りの kv_path 一覧(出現順)
rows=""        # uuid|path|field の LF 区切り(値は含まない)
while IFS=, read -r uuid path field || [ -n "$uuid" ]; do
  uuid=$(printf '%s' "$uuid" | tr -d '\r')
  path=$(printf '%s' "$path" | tr -d '\r')
  field=$(printf '%s' "$field" | tr -d '\r')
  case "$uuid" in ''|'#'*|uuid) continue ;; esac
  is_selected "$uuid" || continue
  if [ -z "$path" ] || [ -z "$field" ]; then
    echo "FAIL  $uuid: malformed row (kv_path/field missing)" >&2
    n_fail=$((n_fail+1)); continue
  fi
  case "$paths" in *"$path"*) ;; *) paths="$paths$path
";; esac
  rows="$rows$uuid|$path|$field
"
done < "$csv"

row_uuid() { # row_uuid <path> <field>: 対応する uuid を返す
  awk -F'|' -v p="$1" -v f="$2" '$2 == p && $3 == f {print $1; exit}' <<< "$rows"
}

# 第2パス: パス単位で処理する。
while IFS= read -r path; do
  [ -n "$path" ] || continue
  fields=$(awk -F'|' -v p="$path" '$2 == p {print $3}' <<< "$rows")
  n_fields=$(printf '%s' "$fields" | grep -c .)

  # 全 field の Bitwarden 値を先に取得する(1 つでも失敗・空ならこのパスは書かない)。
  # 値は一時ファイルに置き、変数にはハッシュだけ持つ(複数行 PEM 対応)。
  tmpd=$(mktemp -d) || {
    echo "FAIL  $path: mktemp failed" >&2
    n_fail=$((n_fail+n_fields)); continue
  }
  want_hashes=""; fetch_ok=1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    u=$(row_uuid "$path" "$f")
    if ! bws_get_value "$u" > "$tmpd/$f.val" 2>/dev/null || [ ! -s "$tmpd/$f.val" ]; then
      echo "FAIL  $u -> $path#$f: cannot read from Bitwarden (or empty; not writing)" >&2
      fetch_ok=0; break
    fi
    want_hashes="$want_hashes$f|$(sha256_stdin < "$tmpd/$f.val")
"
  done <<< "$fields"
  if [ "$fetch_ok" -ne 1 ]; then
    rm -rf "$tmpd"
    n_fail=$((n_fail+n_fields)); continue
  fi

  # 既存確認: SHA-256 で比較する。
  path_exists=0
  if bao kv get -mount="$mount" "$path" >/dev/null 2>&1; then path_exists=1; fi
  all_same=1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    f=${line%%|*}; want=${line#*|}
    same=0
    if existing=$(bao kv get -mount="$mount" -field="$f" "$path" 2>/dev/null) && [ -n "$existing" ]; then
      [ "$(printf '%s' "$existing" | sha256_stdin)" = "$want" ] && same=1
    fi
    unset existing
    [ "$same" -eq 1 ] || all_same=0
  done <<< "$want_hashes"

  if [ "$all_same" -eq 1 ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      echo "SKIP  $(row_uuid "$path" "$f") -> $path#$f (already present, identical)"
      n_skip=$((n_skip+1))
    done <<< "$fields"
    rm -rf "$tmpd"
    continue
  fi

  # 差分ありは上書きしない。同値の field は SKIP、空または差分の field が対象。
  targets=""
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    f=${line%%|*}; want=${line#*|}
    same=0
    if existing=$(bao kv get -mount="$mount" -field="$f" "$path" 2>/dev/null) && [ -n "$existing" ]; then
      [ "$(printf '%s' "$existing" | sha256_stdin)" = "$want" ] && same=1
    fi
    unset existing
    if [ "$same" -eq 1 ]; then
      echo "SKIP  $(row_uuid "$path" "$f") -> $path#$f (already present, identical)"
      n_skip=$((n_skip+1))
    else
      targets="$targets$f
"
    fi
  done <<< "$want_hashes"
  if [ -z "$(printf '%s' "$targets" | grep .)" ]; then rm -rf "$tmpd"; continue; fi

  if [ "$mode" = "--dry-run" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      echo "WOULD $(row_uuid "$path" "$f") -> $path#$f (Bitwarden OK, absent or differs in OpenBao)"
      n_ok=$((n_ok+1))
    done <<< "$targets"
    rm -rf "$tmpd"
    continue
  fi

  # execute: このパスの全 field を 1 回の put/patch で書く(ファイル経由 field=@file)。
  # 既存パスは patch(他 field を壊さない)、無ければ put。
  if [ "$path_exists" -eq 1 ]; then cmd=patch; else cmd=put; fi
  bao_args=()
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    bao_args+=("$f=@$tmpd/$f.val")
  done <<< "$fields"
  if bao kv "$cmd" -mount="$mount" "$path" "${bao_args[@]}" >/dev/null 2>&1; then
    write_ok=1
  else
    write_ok=0
  fi
  if [ "$write_ok" -ne 1 ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      echo "FAIL  $(row_uuid "$path" "$f") -> $path#$f: bao kv $cmd failed" >&2
      n_fail=$((n_fail+1))
    done <<< "$targets"
    rm -rf "$tmpd"
    continue
  fi

  # 書込後の検証: 読み戻して SHA-256 が一致することを確認する。
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    f=${line%%|*}; want=${line#*|}
    u=$(row_uuid "$path" "$f")
    if existing=$(bao kv get -mount="$mount" -field="$f" "$path" 2>/dev/null) && [ -n "$existing" ] && [ "$(printf '%s' "$existing" | sha256_stdin)" = "$want" ]; then
      echo "OK    $u -> $path#$f ($cmd)"
      n_ok=$((n_ok+1))
    else
      echo "FAIL  $u -> $path#$f: read-back mismatch after $cmd" >&2
      n_fail=$((n_fail+1))
    fi
    unset existing
  done <<< "$want_hashes"

  # メタデータ(bws_id, migrated_at)を付ける(KV v2 のみ)。
  if [ "$is_v2" -eq 1 ]; then
    first_field=$(printf '%s' "$fields" | head -1)
    first_uuid=$(row_uuid "$path" "$first_field")
    subpath=${path#"$mount"/}
    migrated_at=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)
    bao kv metadata put -mount="$mount" -custom-metadata=bws_id="$first_uuid" -custom-metadata=migrated_at="$migrated_at" "$subpath" >/dev/null 2>&1 \
      || echo "WARNING: metadata put failed for $path (data は書き込み済み)" >&2
  fi
  rm -rf "$tmpd"
done <<< "$paths"

echo "summary: ${mode#--}=$n_ok skipped=$n_skip failed=$n_fail"
[ "$n_fail" -eq 0 ]
