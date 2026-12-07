#!/bin/bash
# cloudflared を入れて connector を起動する(kigawa-net/infra、hardware/modules/cloudflared)。
#
# 使い方:
#   cloudflared-setup.sh <binary_url> <binary_sha256> <creds_src> <config_src> <unit_src> <tunnel_id> <guard_src> <guard_unit_src> <guard_timer_src>
#
# - バイナリは GitHub releases から取り、checksum が合うまで入れない(#190)。
# - /etc/cloudflared は 700 にする(credentials が中に入るため)。
# - 起動確認までやる。connector が up にならなければここで失敗させる(Terraform の apply が赤になる)。
# - sealed-guard(timer)も入れる。Sealed / 停止した OpenBao に traffic を
#   流さないため(#469 Phase 2 §1 手順5)。入れる間は timer を止め、
#   入れ終わったら起こす(入れ替え中の判定で止められるのを避ける)。
set -euo pipefail

url=$1
sha=$2
creds_src=$3
config_src=$4
unit_src=$5
tunnel_id=$6
guard_src=$7
guard_unit_src=$8
guard_timer_src=$9

creds_dst="/etc/cloudflared/${tunnel_id}.json"
config_dst="/etc/cloudflared/config.yml"
unit_dst="/etc/systemd/system/cloudflared.service"
bin_dst="/usr/local/bin/cloudflared"
guard_dst="/usr/local/bin/cloudflared-sealed-guard.sh"
guard_unit_dst="/etc/systemd/system/cloudflared-guard.service"
guard_timer_dst="/etc/systemd/system/cloudflared-guard.timer"

# 入れ替え中の guard の判定で cloudflared を止められないよう、先に timer を止める
# (初回は unit が無いので失敗する。無視する)。
systemctl stop cloudflared-guard.timer >/dev/null 2>&1 || true

install -d /etc/cloudflared
chmod 700 /etc/cloudflared

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 5 --retry-delay 3 --retry-all-errors -o "$tmp/cloudflared" "$url"
if ! echo "$sha  $tmp/cloudflared" | sha256sum -c - >/dev/null; then
  echo "ERROR: cloudflared の checksum が一致しません" >&2
  exit 1
fi
install -m 755 "$tmp/cloudflared" "$bin_dst"

install -m 600 "$creds_src" "$creds_dst"
install -m 644 "$config_src" "$config_dst"
install -m 644 "$unit_src" "$unit_dst"
install -m 755 "$guard_src" "$guard_dst"
install -m 644 "$guard_unit_src" "$guard_unit_dst"
install -m 644 "$guard_timer_src" "$guard_timer_dst"

systemctl daemon-reload
systemctl enable cloudflared >/dev/null 2>&1 || true
systemctl enable --now cloudflared-guard.timer >/dev/null 2>&1
systemctl restart cloudflared

# 起動しないと later に気づけないので、その場で失敗させる
state=unknown
for _ in $(seq 1 15); do
  state=$(systemctl is-active cloudflared 2>/dev/null || true)
  if [ "$state" = "active" ]; then
    break
  fi
  sleep 1
done
if [ "$state" != "active" ]; then
  echo "ERROR: cloudflared が active になりません(state=$state)" >&2
  systemctl status cloudflared --no-pager >&2 || true
  journalctl -u cloudflared -n 30 --no-pager >&2 || true
  exit 1
fi

# guard の timer も確認する。ここが止まっていると Sealed 時に
# connector が残り、裏が死んでいるのに traffic が来る。
timer_state=$(systemctl is-active cloudflared-guard.timer 2>/dev/null || true)
if [ "$timer_state" != "active" ]; then
  echo "ERROR: cloudflared-guard.timer が active になりません(state=$timer_state)" >&2
  systemctl status cloudflared-guard.timer --no-pager >&2 || true
  exit 1
fi

echo "cloudflared: active (tunnel ${tunnel_id})"
