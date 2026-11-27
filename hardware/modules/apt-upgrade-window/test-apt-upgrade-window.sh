#!/bin/bash
set -euo pipefail
trap 'echo "FAIL - apt-upgrade-window (line $LINENO)" >&2' ERR

if ! command -v terraform >/dev/null; then
  echo "FAIL - terraform が見つからない" >&2
  exit 1
fi

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
render="$work/render"
mkdir -p "$render"
cp "$here/files/apt-daily-upgrade.timer.conf.tpl" "$render/timer.conf.tpl"
cat > "$render/main.tf" <<'EOF'
variable "upgrade_time_utc" {
  type = string
}

locals {
  dropin = templatefile("${path.module}/timer.conf.tpl", {
    upgrade_time_utc = var.upgrade_time_utc
    randomized_delay = "30m"
  })
}
EOF

for time in 03:00 09:00; do
  # 空の一時 root で provider を使わずに描画し、改行を保ったまま比較する。
  env -i PATH="$PATH" HOME="$work" CHECKPOINT_DISABLE=1 \
    terraform -chdir="$render" console -no-color -var="upgrade_time_utc=$time" \
    <<< 'base64encode(local.dropin)' | tr -d '"' | base64 -d > "$work/$time.conf"
  cat > "$work/expected.conf" <<EOF
[Timer]
OnCalendar=
OnCalendar=*-*-* $time:00
RandomizedDelaySec=30m
Persistent=true
EOF
  tail -n +2 "$work/$time.conf" | diff -u "$work/expected.conf" -
  echo "ok - $time の drop-in を描画"
done

fakebin="$work/fakebin"
mkdir -p "$fakebin"
cat > "$fakebin/systemctl" <<'EOF'
#!/bin/bash
echo "systemctl $*" >> "$FAKE_LOG"
case "$1" in
  stop) exit "$STOP_STATUS" ;;
  list-timers) echo "fake apt-daily-upgrade.timer schedule" ;;
esac
EOF
cat > "$fakebin/install" <<'EOF'
#!/bin/bash
echo "install $*" >> "$FAKE_LOG"
exec "$REAL_INSTALL" "$@"
EOF
cat > "$fakebin/touch" <<'EOF'
#!/bin/bash
echo "touch $*" >> "$FAKE_LOG"
exec "$REAL_TOUCH" "$@"
EOF
for command in apt apt-get unattended-upgrade unattended-upgrades sudo; do
  cat > "$fakebin/$command" <<'EOF'
#!/bin/bash
echo "unexpected: ${0##*/}" >> "$FAKE_LOG"
exit 99
EOF
done
chmod +x "$fakebin"/*
ln -s "$(command -v rm)" "$fakebin/rm"

root="$work/root"
dropin_dir="$root/etc/systemd/system/apt-daily-upgrade.timer.d"
dropin="$dropin_dir/90-openbao-window.conf"
stamp="$root/var/lib/systemd/timers/stamp-apt-daily-upgrade.timer"
mkdir -p "$root/tmp" "$(dirname "$stamp")"
touch -t 200001010000 "$stamp"
old_stamp=$(stat -c %Y "$stamp")

for time in 03:00 09:00; do
  staged="$root/tmp/90-openbao-window.conf"
  setup_args=("$root")
  stop_status=0
  if [[ $time == 09:00 ]]; then
    staged="$root/tmp/apt-upgrade-window-test.conf"
    setup_args+=("$staged")
    stop_status=1
  fi
  cp "$work/$time.conf" "$staged"
  : > "$work/calls"
  env -i PATH="$fakebin" FAKE_LOG="$work/calls" STOP_STATUS="$stop_status" \
    REAL_INSTALL="$(command -v install)" REAL_TOUCH="$(command -v touch)" \
    /bin/bash "$here/files/apt-upgrade-window-setup.sh" "${setup_args[@]}" > "$work/setup.out"
  cmp "$work/$time.conf" "$dropin"
  [[ $(stat -c %a "$dropin_dir") == 755 ]]
  [[ $(stat -c %a "$dropin") == 644 ]]
  [[ ! -e "$staged" ]]
  cat > "$work/expected.calls" <<EOF
systemctl stop apt-daily-upgrade.timer
install -d -m 0755 $dropin_dir
install -m 0644 $staged $dropin
systemctl daemon-reload
touch $stamp
systemctl start apt-daily-upgrade.timer
systemctl list-timers apt-daily-upgrade.timer --no-pager
EOF
  diff -u "$work/expected.calls" "$work/calls"
  [[ $(< "$work/setup.out") == 'fake apt-daily-upgrade.timer schedule' ]]
done
[[ $(stat -c %Y "$stamp") -gt "$old_stamp" ]]
echo "ok - 0644 で配置・再適用し、停止と起動の間に stamp を更新"
echo "ok - apt・unattended-upgrade・sudo の呼び出しなし"
echo "OK - apt-upgrade-window"
