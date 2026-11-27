[Unit]
Description=OpenBao の起動時自動 unseal(Shamir。鍵は /etc/openbao/auto-unseal/keys.d)
Documentation=https://github.com/kigawa-net/infra/blob/main/docs/openbao-auto-unseal.md
After=openbao.service
Requires=openbao.service
PartOf=openbao.service
# 鍵が無いとき・意図的に封をしたいときは動かさない
ConditionPathExists=/etc/openbao/auto-unseal/keys.d
ConditionPathExists=!/etc/openbao/auto-unseal.disabled
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Type=oneshot
ExecStart=/usr/local/lib/openbao/openbao-auto-unseal.sh
Environment=FQDN=${fqdn}
Restart=on-failure
RestartSec=15
TimeoutStartSec=180

[Install]
WantedBy=multi-user.target
