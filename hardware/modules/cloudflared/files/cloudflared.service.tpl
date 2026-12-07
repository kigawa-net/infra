[Unit]
Description=cloudflared (OpenBao tunnel connector)
Documentation=https://github.com/kigawa-net/infra/blob/main/hardware/modules/cloudflared/README.md
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${binary_path} --no-autoupdate tunnel --config ${config_path} run
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
