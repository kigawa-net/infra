#!/bin/bash
# NFS サーバ(nfs-kernel-server)の導入と /etc/exports の管理ブロック適用。
# 環境変数で振る舞いを変える(easytier モジュールと同じ方式。単体テスト用):
#   NFS_BLOCK_SRC      適用したい export 行を書いたファイル (既定: /tmp/nfs-exports.block)
#   NFS_EXPORTS_FILE   適用先 (既定: /etc/exports)
#   NFS_ALLOW_CIDR     ufw で許可する CIDR (既定: 192.168.1.0/24)
#   NFS_ENSURE_DOCKER  1 なら docker.service があれば enable --now (既定: 1)
#   DOCKER_SERVICE_FILE docker unit の存在確認パス (既定: /lib/systemd/system/docker.service)
set -eo pipefail
# 追記形にする(先頭にテスト用の偽コマンドを置けるよう。素の ssh remote-exec は
# PATH が最小なので、後ろに system の場所を足すのは本番でも同じ効果)。
export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

BLOCK_SRC="${NFS_BLOCK_SRC:-/tmp/nfs-exports.block}"
EXPORTS_FILE="${NFS_EXPORTS_FILE:-/etc/exports}"
ALLOW_CIDR="${NFS_ALLOW_CIDR:-192.168.1.0/24}"
ENSURE_DOCKER="${NFS_ENSURE_DOCKER:-1}"
DOCKER_SERVICE_FILE="${DOCKER_SERVICE_FILE:-/lib/systemd/system/docker.service}"
MARK="kigawa-iac nfs-server"

export DEBIAN_FRONTEND=noninteractive

# unattended-upgrades 等が apt を掴んでいることがある(main はデスクトップ用途で常時稼働)。
# ロック中は待って再試行し、それ以外の失敗は即座に止める。
APT_LOG="$(mktemp)"
APT_WAIT="${NFS_APT_WAIT:-20}"
for i in $(seq 1 30); do
  if apt-get install -y nfs-kernel-server >"$APT_LOG" 2>&1; then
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

# 管理ブロックを冪等に適用する(手書き行は残す。再適用で重複しない)。
BLOCK_SRC="$BLOCK_SRC" EXPORTS_FILE="$EXPORTS_FILE" MARK="$MARK" python3 - <<'EOF'
import os

src = os.environ["BLOCK_SRC"]
dst = os.environ["EXPORTS_FILE"]
mark = os.environ["MARK"]
begin = f"# BEGIN {mark} (managed, do not edit)"
end = f"# END {mark}"

with open(src) as f:
    desired = f.read().rstrip("\n") + "\n"
block = f"{begin}\n{desired}{end}\n"

try:
    with open(dst) as f:
        current = f.read()
except FileNotFoundError:
    current = ""

if begin in current:
    pre, _, rest = current.partition(begin)
    _, _, post = rest.partition(end)
    # 終端マーカーが無い壊れた状態でも、ブロック以降を捨てて付け直す。
    post = post.lstrip("\n")
    updated = pre.rstrip("\n") + "\n" + block + post
else:
    updated = current.rstrip("\n") + "\n" + block if current.strip() else block

with open(dst, "w") as f:
    f.write(updated)
EOF

exportfs -ra

# ufw が有効なときだけ LAN からの 2049/tcp を許可する(無効/未導入なら何もしない)。
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "^Status: active"; then
  ufw allow from "$ALLOW_CIDR" to any port 2049 proto tcp comment 'nfs-server (kigawa-iac)'
else
  echo "ufw is inactive or missing, skipping firewall rule"
fi

systemctl enable --now nfs-server

# opencode イメージのビルド用。unit が無ければ(未インストール)何もしない。
if [ "$ENSURE_DOCKER" = "1" ]; then
  if [ -e "$DOCKER_SERVICE_FILE" ] || [ -e /etc/systemd/system/docker.service ]; then
    systemctl enable --now docker
  else
    echo "docker.service not found, skipping"
  fi
fi

echo "active exports:"
exportfs -v
