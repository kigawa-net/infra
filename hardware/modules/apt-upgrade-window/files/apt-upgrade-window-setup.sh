#!/bin/bash
set -euo pipefail

# ホスト上では root で実行する。引数 1 で配置先の基点、引数 2 でステージ済みファイルを指定できる。
root=${1:-/}
root=${root%/}
dropin_dir="$root/etc/systemd/system/apt-daily-upgrade.timer.d"
dropin="$dropin_dir/90-openbao-window.conf"
timers_dir="$root/var/lib/systemd/timers"
staged_dropin=${2:-"$root/tmp/90-openbao-window.conf"}
trap 'rm -f -- "$staged_dropin"' EXIT

# 失敗したら、止めた timer を元に戻す(古い設定のまま動き続ける)。
trap 'systemctl start apt-daily-upgrade.timer || true' ERR

# 先に timer を止める。daemon-reload は新しい OnCalendar を即座に評価するため、
# 止める前に設定を置くと、逃した実行として timer がその場で走り、
# unattended-upgrade が OpenBao を再起動しうる。
systemctl stop apt-daily-upgrade.timer || true

install -d -m 0755 "$dropin_dir"
install -m 0644 "$staged_dropin" "$dropin"
systemctl daemon-reload

# Persistent=true のまま時刻を後ろへ動かすと、逃した実行と判定され、
# timer の再開直後に unattended-upgrade が走って OpenBao を再起動しうる。
# timer を止めてから最終実行の stamp を現在時刻に更新し、切り替え時の繰り越しを防ぐ。
if [[ -d "$timers_dir" ]]; then
  touch "$timers_dir/stamp-apt-daily-upgrade.timer"
fi

trap - ERR
systemctl start apt-daily-upgrade.timer
timers=$(systemctl list-timers apt-daily-upgrade.timer --no-pager)
echo "$timers"
