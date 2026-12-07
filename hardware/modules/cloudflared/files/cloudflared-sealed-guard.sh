#!/usr/bin/env bash
# Sealed / 停止した OpenBao に Tunnel の traffic を流さないための guard。
# cloudflared-guard.timer から定期実行される。認証は不要
# (/v1/sys/health は未認証で sealed 状態を返すので token は使わない)。
#
# - 健康 (active=200 / standby=429。standby は active に転送するので捌ける):
#   cloudflared を起動する(止まっていれば)。
# - それ以外 (sealed=503 / 未初期化=501 / OpenBao 停止で接続不可):
#   cloudflared を停止する。Tunnel の connection が消えるので、
#   Cloudflare 側は残りの connector にだけ流す(もう1台も駄目なら edge が 503)。
#
# 冪等: 起動中・停止中の確認をしてから変える。timer が毎回叩いても journal が荒れない。
set -uo pipefail

code=$(curl -sk -m 5 -o /dev/null -w '%{http_code}' https://127.0.0.1:8200/v1/sys/health 2>/dev/null || true)
if [ -z "${code}" ]; then
  code="000"
fi

if [ "${code}" = "200" ] || [ "${code}" = "429" ]; then
  if [ "$(systemctl is-active cloudflared 2>/dev/null || true)" != "active" ]; then
    echo "cloudflared-sealed-guard: openbao は健康(/v1/sys/health=${code})。cloudflared を起動する"
    systemctl start cloudflared
  fi
  exit 0
fi

if [ "$(systemctl is-active cloudflared 2>/dev/null || true)" = "active" ]; then
  echo "cloudflared-sealed-guard: openbao は不健康(/v1/sys/health=${code})。cloudflared を停止する"
  systemctl stop cloudflared
fi
