#!/bin/bash
# openbao-auto-unseal のオフラインテスト。実機・ネットワーク・sudo に触れない。
set -Eeuo pipefail
trap 'echo "FAIL - openbao-auto-unseal (line $LINENO)" >&2' ERR

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# --- unit の描画 ---
if command -v terraform >/dev/null; then
  render="$work/render"
  mkdir -p "$render/files"
  cp "$here/files/openbao-auto-unseal.service.tpl" "$render/files/"
  cat > "$render/main.tf" <<'EOF'
variable "fqdn" { type = string }
locals {
  unit = templatefile("${path.module}/files/openbao-auto-unseal.service.tpl", { fqdn = var.fqdn })
}
EOF
  env -i PATH="$PATH" HOME="$work" CHECKPOINT_DISABLE=1 \
    terraform -chdir="$render" console -no-color -var='fqdn=bao-02.kigawa.net' \
    <<< 'base64encode(local.unit)' | tr -d '"' | base64 -d > "$work/unit"
  grep -Fqx 'Environment=FQDN=bao-02.kigawa.net' "$work/unit"
  grep -Fqx 'PartOf=openbao.service' "$work/unit"
  grep -Fqx 'Requires=openbao.service' "$work/unit"
  grep -Fqx 'ConditionPathExists=!/etc/openbao/auto-unseal.disabled' "$work/unit"
  grep -Fqx 'WantedBy=openbao.service' "$work/unit"
  echo 'ok - unit を描画(FQDN、PartOf/Requires、kill switch、WantedBy)'
fi

# --- 偽の curl ---
fakebin="$work/fakebin"
mkdir -p "$fakebin"
cat > "$fakebin/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >> "$FAKE_LOG"
last="${!#}"
case "$last" in
  */seal-status)
    case "$(< "$STATE_FILE")" in
      unsealed) echo '{"initialized":true,"sealed":false}' ;;
      sealed) echo '{"initialized":true,"sealed":true}' ;;
      *) echo '{"initialized":false,"sealed":true}' ;;
    esac
    exit 0
    ;;
  */unseal)
    body=$(cat)
    printf '%s\n' "$body" >> "$BODY_LOG"
    n=$(( $(cat "$KEY_COUNT") + 1 ))
    echo "$n" > "$KEY_COUNT"
    if [ "$n" -ge 3 ]; then echo unsealed > "$STATE_FILE"; fi
    echo '{"sealed":true}'
    exit 0
    ;;
esac
exit 1
EOF
for command in apt apt-get unattended-upgrade sudo systemctl needrestart; do
  cat > "$fakebin/$command" <<'EOF'
#!/bin/bash
echo "unexpected: ${0##*/}" >> "$FAKE_LOG"
exit 99
EOF
done
for command in tr sleep find install wc; do
  real=$(command -v "$command")
  printf '#!/bin/bash\nexec "%s" "$@"\n' "$real" > "$fakebin/$command"
  chmod +x "$fakebin/$command"
done
chmod +x "$fakebin"/*

run_unit() {
  env -i PATH="$fakebin" FQDN=bao-02.kigawa.net FAKE_LOG="$work/calls" \
    STATE_FILE="$work/state" BODY_LOG="$work/body" KEY_COUNT="$work/count" \
    KEY_DIR="$work/keys" DISABLE_FILE="$work/disabled" WAIT_SECONDS=1 \
    /bin/bash "$here/files/openbao-auto-unseal.sh"
}

mkdir -p "$work/keys"
: > "$work/calls"
: > "$work/body"
echo 0 > "$work/count"

# 1. すでに unsealed
echo unsealed > "$work/state"
out=$(run_unit)
[[ $out == *'すでに unsealed'* ]]
[[ $(grep -c 'unseal' "$work/calls" || true) -eq 0 ]]
echo 'ok - unsealed のときは何もしない'

# 2. sealed → 3 鍵で完了
echo sealed > "$work/state"
echo 0 > "$work/count"
printf 'aaaa1111\n' > "$work/keys/1.txt"
printf 'bbbb2222\n' > "$work/keys/2.txt"
printf 'cccc3333\n' > "$work/keys/3.txt"
out=$(run_unit)
[[ $out == *'unseal した(3 個目の鍵で完了)'* ]]
[[ $(< "$work/state") == unsealed ]]
grep -Fq '{"key":"aaaa1111"}' "$work/body"
# スクリプトの出力に鍵が漏れていない
! grep -Eq 'aaaa1111|bbbb2222|cccc3333' <<< "$out"
echo 'ok - sealed のとき 3 鍵で unseal し、鍵を出力しない'

# 3. kill switch
echo sealed > "$work/state"
: > "$work/disabled"
out=$(run_unit)
[[ $out == *'無効化ファイル'* ]]
echo 'ok - 無効化ファイルがあれば何もしない'
rm -f "$work/disabled"

# 4. 鍵が無い
rm -f "$work/keys/"*.txt
echo sealed > "$work/state"
if out=$(run_unit 2>&1); then
  echo 'FAIL - 鍵が無いのに成功した' >&2
  exit 1
fi
[[ $out == *'unseal 鍵が無い'* ]]
echo 'ok - 鍵が無ければ失敗する(手動 unseal を促す)'

# 5. setup script(基点を差し替えて、配置と enable を確認)
cat > "$fakebin/systemctl" <<'EOF'
#!/bin/bash
echo "systemctl $*" >> "$FAKE_LOG"
[ "$1" = is-enabled ] && echo enabled
exit 0
EOF
chmod +x "$fakebin/systemctl"
root="$work/root"
mkdir -p "$root/tmp"
cp "$here/files/openbao-auto-unseal.sh" "$root/tmp/u.sh"
cp "$work/unit" "$root/tmp/u.service"
: > "$work/calls"
out=$(env -i PATH="$fakebin" FAKE_LOG="$work/calls" \
  /bin/bash "$here/files/openbao-auto-unseal-setup.sh" "$root/tmp/u.sh" "$root/tmp/u.service" "$root")
[[ $out == *'鍵の数: 0'* ]]
[[ $(stat -c %a "$root/usr/local/lib/openbao/openbao-auto-unseal.sh") == 755 ]]
[[ $(stat -c %a "$root/etc/systemd/system/openbao-auto-unseal.service") == 644 ]]
[[ $(stat -c %a "$root/etc/openbao/auto-unseal/keys.d") == 700 ]]
grep -Fqx 'systemctl daemon-reload' "$work/calls"
grep -Fqx 'systemctl reenable openbao-auto-unseal.service' "$work/calls"
printf 'aaaa1111\n' > "$root/etc/openbao/auto-unseal/keys.d/1.txt"
out=$(env -i PATH="$fakebin" FAKE_LOG="$work/calls" \
  /bin/bash "$here/files/openbao-auto-unseal-setup.sh" "$root/tmp/u.sh" "$root/tmp/u.service" "$root")
[[ $out == *'鍵の数: 1'* ]]
bash -n "$here/files/openbao-auto-unseal-setup.sh"
bash -n "$here/files/openbao-auto-unseal.sh"
echo 'ok - setup が 0755/0644/0700 で配置し、enable する(鍵は触らない)'

echo 'OK - openbao-auto-unseal'
