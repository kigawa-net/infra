#!/usr/bin/env bash
# docker-engine-setup.sh のオフラインテスト。実機・apt に触れない。
# 使い方: bash hardware/modules/docker-engine/test-docker-engine-setup.sh
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/files/docker-engine-setup.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fails=0
check() { # 名前 期待 実際
  if [ "$2" = "$3" ]; then echo "ok   - $1"; else echo "FAIL - $1 (expected=$2 actual=$3)"; fails=$((fails + 1)); fi
}

mkdir -p "$work/fakebin"
cat > "$work/fakebin/apt-get" <<'EOS'
#!/bin/sh
echo "apt-get $*" >> "$FAKE_LOG"
[ -z "${FAKE_COUNT:-}" ] && exit 0
n=$(cat "$FAKE_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_COUNT"
if [ "$n" -lt 3 ]; then
  echo "E: Could not get lock /var/lib/dpkg/lock-frontend. It is held by process 99 (apt-get)" >&2
  exit 100
fi
exit 0
EOS
printf '#!/bin/sh\necho "systemctl $*" >> "$FAKE_LOG"\n' > "$work/fakebin/systemctl"
printf '#!/bin/sh\necho "docker $*" >> "$FAKE_LOG"\n' > "$work/fakebin/docker"
chmod +x "$work/fakebin/"*

run() {
  : > "$work/log"
  PATH="$work/fakebin:$PATH" FAKE_LOG="$work/log" \
    FAKE_COUNT="${FAKE_COUNT:-}" DOCKER_APT_WAIT="${DOCKER_APT_WAIT:-20}" \
    DOCKER_PACKAGES="${DOCKER_PACKAGES:-docker.io}" \
    bash "$script" > "$work/out" 2>&1
}

# 1. 通常: docker.io を入れて daemon を有効化
run; rc=$?
check "成功する" 0 "$rc"
check "docker.io を入れる" 1 "$(grep -c '^apt-get install -y docker.io' "$work/log")"
check "docker を enable --now する" 1 "$(grep -c '^systemctl enable --now docker' "$work/log")"

# 2. apt ロック中は待って再試行する
: > "$work/apt-count"; FAKE_COUNT="$work/apt-count" DOCKER_APT_WAIT=0 run; rc=$?
check "aptロックでも最終的に成功する" 0 "$rc"
check "apt を3回試す" 3 "$(grep -c '^apt-get install' "$work/log")"

if [ "$fails" -ne 0 ]; then echo "$fails FAILURES"; exit 1; fi
echo "all tests passed"
