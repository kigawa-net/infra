#!/usr/bin/env bash
# nfs-server-setup.sh のオフラインテスト。偽の apt-get / exportfs / ufw / systemctl を使い、
# 実機にも apt にも触れない。使い方: bash hardware/modules/nfs-server/test-nfs-server-setup.sh
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/files/nfs-server-setup.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fails=0
check() { # 名前 期待 実際
  if [ "$2" = "$3" ]; then echo "ok   - $1"; else echo "FAIL - $1 (expected=$2 actual=$3)"; fails=$((fails + 1)); fi
}

# 偽コマンド群
mkdir -p "$work/fakebin"
printf '#!/bin/sh\necho "apt-get $*" >> "$FAKE_LOG"\n' > "$work/fakebin/apt-get"
printf '#!/bin/sh\necho "exportfs $*" >> "$FAKE_LOG"\n' > "$work/fakebin/exportfs"
printf '#!/bin/sh\nif [ "$1" = "status" ]; then echo "Status: active"; else echo "ufw $*" >> "$FAKE_LOG"; fi\n' > "$work/fakebin/ufw"
printf '#!/bin/sh\necho "systemctl $*" >> "$FAKE_LOG"\n' > "$work/fakebin/systemctl"
chmod +x "$work/fakebin/"*

cat > "$work/block" <<'EOF'
/home/kigawa/.local/share/opencode 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
/home/kigawa/dev 192.168.1.0/24(rw,sync,no_subtree_check,no_root_squash)
EOF

run() { # 外側で NFS_ENSURE_DOCKER / DOCKER_SERVICE_FILE を上書きできる
  : > "$work/log"
  PATH="$work/fakebin:$PATH" FAKE_LOG="$work/log" \
    NFS_BLOCK_SRC="$work/block" NFS_EXPORTS_FILE="$work/exports" \
    NFS_ALLOW_CIDR="192.168.1.0/24" NFS_ENSURE_DOCKER="${NFS_ENSURE_DOCKER:-0}" \
    DOCKER_SERVICE_FILE="${DOCKER_SERVICE_FILE:-$work/no-such.service}" \
    bash "$script" > "$work/out" 2>&1
}

# 1. 初回: パッケージ導入・ブロック作成・exportfs・ufw・サービス起動
rm -f "$work/exports"
run; rc=$?
check "初回は成功する" 0 "$rc"
check "nfs-kernel-server を入れる" 1 "$(grep -c '^apt-get install -y nfs-kernel-server' "$work/log")"
check "管理ブロックを作る" 1 "$(grep -c 'BEGIN kigawa-iac nfs-server' "$work/exports")"
check "export 2行が入る" 2 "$(grep -c '192.168.1.0/24(rw,sync' "$work/exports")"
check "exportfs -ra する" 1 "$(grep -c '^exportfs -ra' "$work/log")"
check "ufw で 2049/tcp を許可する" 1 "$(grep -c '^ufw allow from 192.168.1.0/24 to any port 2049 proto tcp' "$work/log")"
check "nfs-server を enable --now する" 1 "$(grep -c '^systemctl enable --now nfs-server' "$work/log")"
check "ENSURE_DOCKER=0 では docker に触れない" 0 "$(grep -c 'docker' "$work/log")"

# 2. 再適用: ブロックは重複しない(冪等)
run; rc=$?
check "再適用も成功する" 0 "$rc"
check "BEGIN マーカーは1つだけ" 1 "$(grep -c 'BEGIN kigawa-iac nfs-server' "$work/exports")"

# 3. 手書き行は残す
printf '#手書きの行\n/mnt/data 10.0.0.0/8(ro)\n' > "$work/exports"
run; rc=$?
check "手書きがあっても成功する" 0 "$rc"
check "手書き行を残す" 1 "$(grep -c '^/mnt/data' "$work/exports")"
check "管理ブロックを追加する" 1 "$(grep -c 'BEGIN kigawa-iac nfs-server' "$work/exports")"

# 4. docker 確保: unit があるときだけ enable --now する
touch "$work/docker.service"
NFS_ENSURE_DOCKER=1 DOCKER_SERVICE_FILE="$work/docker.service" run; rc=$?
check "docker unit ありは成功する" 0 "$rc"
check "docker を enable --now する" 1 "$(grep -c '^systemctl enable --now docker' "$work/log")"
NFS_ENSURE_DOCKER=1 DOCKER_SERVICE_FILE="$work/no-such.service" run; rc=$?
check "docker unit なしでも成功する" 0 "$rc"
check "docker unit なしは起動しない" 0 "$(grep -c '^systemctl enable --now docker' "$work/log")"

if [ "$fails" -ne 0 ]; then echo "$fails FAILURES"; exit 1; fi
echo "all tests passed"
