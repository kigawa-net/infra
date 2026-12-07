[Unit]
Description=cloudflared sealed guard (Sealed 時は connector を止める)
Documentation=https://github.com/kigawa-net/infra/blob/main/hardware/modules/cloudflared/README.md
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/cloudflared-sealed-guard.sh
