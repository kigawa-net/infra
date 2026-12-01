#!/bin/bash
# EasyTier のバイナリを、SHA-256 を照合してから入れ、systemd サービスとして起動する。
# 必須の環境変数: ET_VERSION(例: 2.7.0)、ET_ARCH(x86_64 / aarch64)、ET_SHA256(配布 zip の SHA-256)
# 任意: ET_UFW_ALLOW(空白区切りの 11010/tcp など)。ufw が入っていれば、そのポートの受信を許可する。
# 任意: ET_OVERLAY_CIDR(Overlay のネットワーク)と ET_OVERLAY_ALLOW(許可するポート)。ufw が入っていれば、Overlay からの受信を、ET_OVERLAY_ALLOW だけに絞る。
# 設定ファイルは /tmp/easytier.toml(ET_CONFIG_SRC で変更可)から読む。
# credential 認証のエッジでは /tmp/easytier-credential.env(ET_CREDENTIAL_SRC で変更可)から
# ET_CREDENTIAL を読み、0600 の $conf_dir/credential.env に移して unit の EnvironmentFile で参照する。
# 理由: TOML の [secure_mode] に秘密鍵だけ書いても公開鍵の導出が行われず handshake が失敗するため、
# 自分の認証は CLI/ENV 経路(--credential / ET_CREDENTIAL)に任せる。Secret はプロセス引数に出さない。
# hub も同様に TOML だけでは鍵が生成されず 'local private key is not set' で全接続を落とすため、
# ET_SECURE_MODE=true の Environment 行で process_secure_mode_cfg を通す。値は true/false のみで Secret ではない。
# ET_BIN_DIR / ET_CONF_DIR / ET_UNIT_DIR / ET_DOWNLOAD_BASE は、テスト(test-easytier-setup.sh)で差し替える。
set -eo pipefail
export PATH="${PATH:+$PATH:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
umask 077

: "${ET_VERSION:?}" "${ET_ARCH:?}" "${ET_SHA256:?}"
bin_dir="${ET_BIN_DIR:-/usr/local/bin}"
conf_dir="${ET_CONF_DIR:-/etc/easytier}"
unit_dir="${ET_UNIT_DIR:-/etc/systemd/system}"
config_src="${ET_CONFIG_SRC:-/tmp/easytier.toml}"
credential_src="${ET_CREDENTIAL_SRC:-/tmp/easytier-credential.env}"
base="${ET_DOWNLOAD_BASE:-https://github.com/EasyTier/EasyTier/releases/download}"
zip_name="easytier-linux-${ET_ARCH}-v${ET_VERSION}.zip"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 入っているバージョンが同じなら、ダウンロードを省く(設定だけ更新する)。
installed=""
if [ -x "$bin_dir/easytier-core" ]; then
  installed=$("$bin_dir/easytier-core" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
fi

if [ "$installed" != "$ET_VERSION" ]; then
  if ! command -v unzip >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    apt-get update -y
    apt-get install -y curl unzip
  fi
  curl -fsSL --retry 5 --retry-delay 3 -o "$work/$zip_name" "$base/v${ET_VERSION}/$zip_name"
  actual=$(sha256sum "$work/$zip_name" | cut -d' ' -f1)
  if [ "$actual" != "$ET_SHA256" ]; then
    echo "SHA-256 mismatch for $zip_name: expected=$ET_SHA256 actual=$actual" >&2
    exit 1
  fi
  unzip -q -o "$work/$zip_name" -d "$work/x"
  core=$(find "$work/x" -type f -name easytier-core | head -n1)
  cli=$(find "$work/x" -type f -name easytier-cli | head -n1)
  if [ -z "$core" ] || [ -z "$cli" ]; then
    echo "easytier-core / easytier-cli not found in $zip_name" >&2
    exit 1
  fi
  install -d -m 755 "$bin_dir"
  install -m 755 "$core" "$bin_dir/easytier-core"
  install -m 755 "$cli" "$bin_dir/easytier-cli"
fi

# Secret を含むので 0600。ディレクトリも root 専用。
install -d -m 700 "$conf_dir"
install -m 600 "$config_src" "$conf_dir/easytier.toml"

# credential.env があるときだけ unit に EnvironmentFile を付ける。無いときは従来どおり。
credential_env_line=""
if [ -f "$credential_src" ] && grep -q '^ET_CREDENTIAL=.\+' "$credential_src" 2>/dev/null; then
  install -m 600 "$credential_src" "$conf_dir/credential.env"
  credential_env_line="EnvironmentFile=$conf_dir/credential.env"
fi

# Secure Mode の鍵生成は TOML だけでは行われないため、ET_SECURE_MODE=true を unit に書く。
secure_env_line=""
if [ "${ET_SECURE_MODE:-false}" = "true" ]; then
  secure_env_line="Environment=ET_SECURE_MODE=true"
fi

cat > "$unit_dir/easytier.service" <<UNIT
[Unit]
Description=EasyTier
After=network-online.target
Wants=network-online.target

[Service]
${credential_env_line}
${secure_env_line}
ExecStart=$bin_dir/easytier-core -c $conf_dir/easytier.toml
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
chmod 644 "$unit_dir/easytier.service"

if [ -n "${ET_UFW_ALLOW:-}" ] && command -v ufw >/dev/null 2>&1; then
  for rule in $ET_UFW_ALLOW; do
    ufw allow "$rule" comment 'easytier'
  done
fi

# Overlay からの受信を絞る。送信元アドレスで絞る(インターフェース名は、設定の変更と再起動が要るため使わない)。
# 先に deny を足し、あとから allow を `insert 1` で先頭に入れる(ufw は順序で評価する。再実行しても、既存のルールは skip される)。
if [ -n "${ET_OVERLAY_CIDR:-}" ] && command -v ufw >/dev/null 2>&1; then
  ufw insert 1 deny in from "$ET_OVERLAY_CIDR" to any comment 'easytier overlay deny'
  for rule in ${ET_OVERLAY_ALLOW:-}; do
    ufw insert 1 allow in from "$ET_OVERLAY_CIDR" to any port "${rule%/*}" proto "${rule#*/}" comment 'easytier overlay allow'
  done
fi

systemctl daemon-reload
systemctl enable easytier.service
systemctl restart easytier.service

echo "=== EasyTier ==="
"$bin_dir/easytier-core" --version || true
systemctl --no-pager --full status easytier.service || true
