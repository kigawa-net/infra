[Unit]
Description=cloudflared sealed guard (timer)
Documentation=https://github.com/kigawa-net/infra/blob/main/hardware/modules/cloudflared/README.md

[Timer]
OnBootSec=1min
OnUnitActiveSec=30s

[Install]
WantedBy=timers.target
