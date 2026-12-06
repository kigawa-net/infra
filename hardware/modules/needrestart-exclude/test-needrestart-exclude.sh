#!/bin/bash
set -Eeuo pipefail
trap 'echo "FAIL - needrestart-exclude (line $LINENO)" >&2' ERR

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d "$here/.test-needrestart-exclude.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

# 実際の locals と変数宣言を、provider の無い一時 root で評価する。
render="$work/render"
mkdir -p "$render/files"
# secret-stage.sh はリポジトリ直下の lib/ にあり、一時 root からの相対パス
# (${path.module}/../../../lib)では解決できない。テスト用に files/ へ置き、
# 参照だけを書き換える。
cp "$here/../../../lib/secret-stage.sh" "$render/files/secret-stage.sh"
sed -e '/^resource /,$d' \
    -e 's#\${path.module}/../../../lib/secret-stage.sh#\${path.module}/files/secret-stage.sh#' \
    "$here/main.tf" > "$render/main.tf"
cp "$here/variables.tf" "$render/"
cp "$here/files/needrestart-exclude.conf.tpl" "$here/files/needrestart-exclude-setup.sh" "$render/files/"
env -i PATH="$PATH" HOME="$work" CHECKPOINT_DISABLE=1 \
  terraform -chdir="$render" console -no-color \
  -var='host=unused' -var='ssh_user=unused' -var='ssh_private_key=unused' -var='sudo_password=unused' \
  -var='units=["openbao.service", "example@instance-1.service"]' \
  <<< 'base64encode(local.dropin)' | tr -d '"' | base64 -d > "$work/rendered.conf"
cat > "$work/expected.rules" <<'EOF'
$nrconf{override_rc}{qr(^openbao\.service$)} = 0;
$nrconf{override_rc}{qr(^example\@instance-1\.service$)} = 0;
EOF
tail -n +2 "$work/rendered.conf" | diff -u "$work/expected.rules" -
echo 'ok - 複数 unit の描画と . @ のエスケープ'

fakebin="$work/fakebin"
mkdir -p "$fakebin/real"
for command in install perl; do
  ln -s "$(command -v "$command")" "$fakebin/real/$command"
  cat > "$fakebin/$command" <<'EOF'
#!/bin/bash
command=${0##*/}
echo "$command" >> "$FAKE_LOG"
exec "${0%/*}/real/$command" "$@"
EOF
  chmod +x "$fakebin/$command"
done
for command in apt apt-get unattended-upgrade unattended-upgrades sudo needrestart systemctl; do
  cat > "$fakebin/$command" <<'EOF'
#!/bin/bash
echo "unexpected: ${0##*/}" >> "$FAKE_LOG"
exit 99
EOF
  chmod +x "$fakebin/$command"
done
for command in mktemp mv rm sed; do
  ln -s "$(command -v "$command")" "$fakebin/$command"
done

root="$work/root"
staged="$work/staged.conf"
dropin_dir="$root/etc/needrestart/conf.d"
dropin="$dropin_dir/90-needrestart-exclude.conf"
calls="$work/calls"

run_setup() {
  env -i PATH="$fakebin" FAKE_LOG="$calls" \
    /bin/bash "$here/files/needrestart-exclude-setup.sh" "$root" "$staged"
}

mkdir -p "$root"
cp "$work/rendered.conf" "$staged"
: > "$calls"
run_setup > "$work/setup.out"
[[ $(< "$work/setup.out") == 'needrestart が無いため何もしない' ]]
[[ ! -e "$root/etc" && ! -e "$staged" && ! -s "$calls" ]]
echo 'ok - needrestart のディレクトリが無い場合はステージ済みファイルだけ削除'

mkdir -p "$root/etc/needrestart"
cp "$work/rendered.conf" "$staged"
run_setup > "$work/setup.out"
cmp "$work/rendered.conf" "$dropin"
[[ $(stat -c %a "$dropin_dir") == 755 && $(stat -c %a "$dropin") == 644 ]]
[[ ! -e "$staged" ]]
{
  echo '除外の設定を確認しました'
  cat "$work/expected.rules"
} | diff -u - "$work/setup.out"
echo 'ok - 検証した設定を 0644 で配置し、両方の設定行を出力'

printf '%s\n' '$nrconf{override_rc}{qr(^broken\.service$)} = ;' > "$staged"
if run_setup > "$work/setup.out" 2> "$work/setup.err"; then
  echo 'FAIL - Perl の構文エラーで処理が成功した' >&2
  exit 1
fi
grep -Fq 'needrestart 除外設定の Perl 検証に失敗しました' "$work/setup.err"
cmp "$work/rendered.conf" "$dropin"
[[ ! -e "$staged" ]]
[[ $(find "$dropin_dir" -mindepth 1 -maxdepth 1 -printf '%f\n') == '90-needrestart-exclude.conf' ]]
echo 'ok - 構文エラー時は既存の設定を保持し、一時ファイルを削除'

printf '%s\n' install install perl install install perl | diff -u - "$calls"
echo 'ok - apt・unattended-upgrade・sudo・needrestart・systemctl の呼び出しなし'
echo 'OK - needrestart-exclude'
