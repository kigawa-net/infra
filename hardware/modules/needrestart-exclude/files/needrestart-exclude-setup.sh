#!/bin/bash
set -euo pipefail

base=${1:-/}
staged=${2:?ステージ済み設定ファイルを指定してください}
candidate=
trap 'rm -f -- "$staged" "${candidate:-}"' EXIT

[[ $base == /* ]] || base="$PWD/$base"
config_dir="${base%/}/etc/needrestart"
if [[ ! -d $config_dir ]]; then
  echo 'needrestart が無いため何もしない'
  exit 0
fi

dropin_dir="$config_dir/conf.d"
dropin="$dropin_dir/90-needrestart-exclude.conf"
install -d -m 0755 -- "$dropin_dir"
# 同じディレクトリ内で検証してから rename する。一時ファイルは *.conf に該当しない。
candidate=$(mktemp "$dropin_dir/.90-needrestart-exclude.XXXXXXXX")
install -m 0644 -- "$staged" "$candidate"
if ! perl -e '
    our %nrconf;
    my $result = do $ARGV[0];
    die $@ if $@;
    # 最後の代入式の値 0 は、設定を正常に読み込んだ場合にも返る。
    die "$ARGV[0]: $!\n" unless defined $result;
  ' "$candidate"; then
  echo 'needrestart 除外設定の Perl 検証に失敗しました' >&2
  exit 1
fi
mv -fT -- "$candidate" "$dropin"
candidate=

echo '除外の設定を確認しました'
sed -n '/^\$nrconf{override_rc}/p' "$dropin"
