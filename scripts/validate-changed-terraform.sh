#!/usr/bin/env bash
# 変更された .tf だけを対象に、秘密を使わずに fmt / validate する。
# PR と main の CI、および手元の確認で使う。BASE_REF で比較元を指定できる。
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

base=${BASE_REF:-origin/main}
# 新規ブランチ(all zero)や、まだ取得していない ref のときは HEAD~1 に落とす
if ! git rev-parse --verify -q "$base" >/dev/null 2>&1; then
  if [[ "$base" == origin/* ]] && git fetch --no-tags --depth=50 origin "${base#origin/}" >/dev/null 2>&1; then
    :
  else
    echo "base ref '$base' が見つからないため HEAD~1 を使います" >&2
    base=HEAD~1
  fi
fi

if ! git diff --name-only --diff-filter=ACMR "$base"...HEAD -- '*.tf' >/dev/null 2>&1; then
  echo "git diff に失敗しました(base=$base)" >&2
  exit 1
fi

mapfile -t files < <(git diff --name-only --diff-filter=ACMR "$base"...HEAD -- '*.tf')
if [ "${#files[@]}" -eq 0 ]; then
  echo "変更された .tf はありません"
  exit 0
fi
printf '対象ファイル: %d 件\n' "${#files[@]}"

echo "== terraform fmt -check"
terraform fmt -check -diff "${files[@]}"

echo "== terraform validate"
mapfile -t dirs < <(
  for f in "${files[@]}"; do
    d=$(dirname "$f")
    while [ "$d" != "." ] && [ "$d" != "/" ]; do
      if [ -f "$d/main.tf" ] || [ -f "$d/versions.tf" ]; then
        echo "$d"
        break
      fi
      d=$(dirname "$d")
    done
  done | sort -u
)

if [ "${#dirs[@]}" -eq 0 ]; then
  echo "validate 対象の root / module が見つかりません"
  exit 0
fi

for d in "${dirs[@]}"; do
  printf '\n-- %s\n' "$d"
  terraform -chdir="$d" init -backend=false -input=false -no-color >/dev/null
  terraform -chdir="$d" validate -no-color
done

printf '\n%d ディレクトリを validate しました\n' "${#dirs[@]}"
