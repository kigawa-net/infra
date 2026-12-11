#!/bin/bash
# Docker Engine (docker.io) の導入と daemon の有効化。イメージビルド用。
# 環境変数で振る舞いを変える(nfs-server モジュールと同じ方式。単体テスト用):
#   DOCKER_PACKAGES    導入パッケージ(空白区切り。既定: "docker.io")
#   DOCKER_APT_WAIT    apt ロック待ち秒数 (既定: 20)
set -eo pipefail
# 追記形にする(テスト用の偽コマンドを先頭に置けるよう)。
export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive

PACKAGES="${DOCKER_PACKAGES:-docker.io}"
APT_WAIT="${DOCKER_APT_WAIT:-20}"

# unattended-upgrades 等が apt を掴んでいることがある。ロック中は待って再試行。
APT_LOG="$(mktemp)"
# shellcheck disable=SC2086
for i in $(seq 1 30); do
  if apt-get install -y $PACKAGES >"$APT_LOG" 2>&1; then
    break
  elif grep -q "Could not get lock" "$APT_LOG" && [ "$i" -lt 30 ]; then
    echo "apt is locked, waiting ${APT_WAIT}s ($i/30)..."
    sleep "$APT_WAIT"
  else
    echo "apt-get install failed:"
    cat "$APT_LOG"
    rm -f "$APT_LOG"
    exit 1
  fi
done
rm -f "$APT_LOG"

systemctl enable --now docker
docker version --format 'docker engine: {{.Server.Version}}'
