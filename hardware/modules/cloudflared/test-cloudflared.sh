#!/usr/bin/env bash
# modules/cloudflared の描画テスト(実機・秘密・ネットワークに触れない)。
#  - config.yml.tpl / cloudflared.service.tpl を templatefile で描画して中身を見る
#  - tunnel secret が config / unit に出ないこと(credentials JSON 以外に出ない)
#  - setup script の構文と、checksum 検証・起動確認が入っていること
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mod="$here"
pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
ng()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { # check <名前> <期待> <実際>
  if [ "$2" = "$3" ]; then ok "$1"; else ng "$1 (期待=$2 実際=$3)"; fi
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

TUNNEL_ID="11111111-2222-3333-4444-555555555555"
SECRET="c2VjcmV0LXZhbHVlLXRoYXQtbXVzdC1ub3QtYXBwZWFyLWluLWNvbmZpZy1vci11bml0"

cat > "$work/main.tf" <<TF
output "config" {
  value = templatefile("$mod/files/config.yml.tpl", {
    tunnel_id        = "$TUNNEL_ID"
    credentials_path = "/etc/cloudflared/$TUNNEL_ID.json"
    hostname         = "bao.kigawa.net"
    origin           = "https://127.0.0.1:8200"
    fqdn             = "bao-02.kigawa.net"
  })
}
output "unit" {
  value = templatefile("$mod/files/cloudflared.service.tpl", {
    binary_path = "/usr/local/bin/cloudflared"
    config_path = "/etc/cloudflared/config.yml"
  })
}
TF

if ! terraform -chdir="$work" init -input=false -no-color > "$work/init.log" 2>&1; then
  echo "FAIL - terraform init" >&2
  tail -5 "$work/init.log" >&2
  exit 1
fi
if ! terraform -chdir="$work" apply -auto-approve -input=false -no-color > "$work/apply.log" 2>&1; then
  echo "FAIL - terraform apply" >&2
  tail -10 "$work/apply.log" >&2
  exit 1
fi

config=$(terraform -chdir="$work" output -raw config)
unit=$(terraform -chdir="$work" output -raw unit)

# --- config.yml
check "tunnel id が入る" 1 "$(printf '%s\n' "$config" | grep -c "^tunnel: $TUNNEL_ID\$")"
check "credentials-file のパス" 1 "$(printf '%s\n' "$config" | grep -c "^credentials-file: /etc/cloudflared/$TUNNEL_ID.json\$")"
check "公開ホスト名の ingress" 1 "$(printf '%s\n' "$config" | grep -c "hostname: bao.kigawa.net")"
check "裏側は loopback の OpenBao" 1 "$(printf '%s\n' "$config" | grep -c "service: https://127.0.0.1:8200")"
check "originServerName はノードの FQDN" 1 "$(printf '%s\n' "$config" | grep -c "originServerName: bao-02.kigawa.net")"
check "それ以外は 404(最後の ingress)" "http_status:404" "$(printf '%s\n' "$config" | grep 'service: http_status' | tail -1 | sed 's/.*service: //')"
check "config に秘密が入らない" 0 "$(printf '%s\n' "$config" | grep -c "$SECRET")"
check "ingress は2件" 2 "$(printf '%s\n' "$config" | grep -c '  - hostname:\|  - service:')"

# --- unit
check "ExecStart が tunnel run" 1 "$(printf '%s\n' "$unit" | grep -c '^ExecStart=/usr/local/bin/cloudflared --no-autoupdate tunnel --config /etc/cloudflared/config.yml run$')"
check "失敗しても起き直す" 1 "$(printf '%s\n' "$unit" | grep -c '^Restart=always$')"
check "自動起動" 1 "$(printf '%s\n' "$unit" | grep -c '^WantedBy=multi-user.target$')"
check "unit に秘密が入らない" 0 "$(printf '%s\n' "$unit" | grep -c "$SECRET")"

# --- setup script
setup="$mod/files/cloudflared-setup.sh"
if bash -n "$setup" 2>/dev/null; then ok "setup script の構文"; else ng "setup script の構文"; fi
check "checksum が合うまで入れない" 1 "$(grep -c 'sha256sum -c' "$setup")"
check "起動が active にならなければ失敗する" 1 "$(grep -c 'cloudflared が active になりません' "$setup")"
check "credentials を 600 で置く" 1 "$(grep -c 'install -m 600' "$setup")"
check "/etc/cloudflared は 700" 1 "$(grep -c 'chmod 700 /etc/cloudflared' "$setup")"

# --- module main.tf(秘密の扱い)
check "trigger には秘密のハッシュだけ" 1 "$(grep -c 'credentials_sha = sha256(local.credentials)' "$mod/main.tf")"
check "trigger に生の secret を入れない" 0 "$(grep -c 'tunnel_secret *= *var.tunnel_secret$' "$mod/main.tf" | head -1)"

echo "---"
echo "pass=$pass fail=$fail"
[ "$fail" = 0 ]
