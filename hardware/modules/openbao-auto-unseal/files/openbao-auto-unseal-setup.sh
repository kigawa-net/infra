#!/bin/bash
# modules/openbao-auto-unseal が remote-exec(sudo 経由)で実行する。冪等。
# 鍵(keys.d の中身)には触れない。鍵は別途、手動で置く。
# 引数 1: ステージしたスクリプト、引数 2: ステージした unit、引数 3: テスト用の基点(既定 /)
set -euo pipefail

staged_script=${1:?自動 unseal のスクリプトを指定してください}
staged_unit=${2:?systemd unit を指定してください}
root=${3:-}
root=${root%/}

install -d -m 0755 "$root/usr/local/lib/openbao"
install -m 0755 "$staged_script" "$root/usr/local/lib/openbao/openbao-auto-unseal.sh"

install -d -m 0700 "$root/etc/openbao/auto-unseal"
install -d -m 0700 "$root/etc/openbao/auto-unseal/keys.d"

install -d -m 0755 "$root/etc/systemd/system"
install -m 0644 "$staged_unit" "$root/etc/systemd/system/openbao-auto-unseal.service"
systemctl daemon-reload
# WantedBy を変えたときに古い symlink を残さない(reenable は disable + enable)。
systemctl reenable openbao-auto-unseal.service >/dev/null

if [ -e "$root/etc/openbao/auto-unseal.disabled" ]; then
  echo '無効化ファイル(/etc/openbao/auto-unseal.disabled)があるため、自動 unseal は動きません'
fi

keys=$(find "$root/etc/openbao/auto-unseal/keys.d" -maxdepth 1 -type f -name '*.txt' | wc -l)
echo "openbao-auto-unseal: 有効($(systemctl is-enabled openbao-auto-unseal.service))。鍵の数: $keys"
if [ "$keys" -eq 0 ]; then
  echo 'openbao-auto-unseal: 鍵がまだ無い。unseal-key-*.txt を keys.d に置くこと(0600 root)' >&2
fi
