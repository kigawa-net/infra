terraform {
  required_providers {
    null = {
      source = "hashicorp/null"
    }
  }
}

# OpenBao のノード(raft の voter)を構築する(issue kigawa-net/infra#327、docs/openbao-implementation-design.md §2)。
# 構成の本体は files/openbao-node-setup.sh(冪等)。設定は files/openbao.hcl.tpl から描画する。
#
# 範囲と前提:
#   - 初期化(bao operator init)と unseal は、この module の対象外(手動、別手順)。鍵・root token はどこにも保存しない。
#   - TLS の証明書・秘密鍵は、この module を通らない。ノード自身が certbot で Let's Encrypt から発行・更新する
#     (DNS-01 / Cloudflare)。Terraform が渡すのは Cloudflare の API トークンだけ(README を参照)。
#   - ホストの FW(8200 / 8201 / 22 の制限)は、この module では扱わない(呼び出し側の modules/host-hardening が ufw を入れる)。README を参照。
#   - 証明書の更新は deploy hook が SIGHUP で再読込する。設定・unit の変更は再起動する。

locals {
  deb_url = "https://github.com/openbao/openbao/releases/download/v${var.openbao_version}/openbao_${var.openbao_version}_linux_amd64.deb"

  # 自分自身は retry_join に入れない(raft の join 先は、他のノードだけ。fqdn で判定する)
  retry_peers = [for p in var.peers : p if p.fqdn != var.fqdn]

  config = templatefile("${path.module}/files/openbao.hcl.tpl", {
    fqdn                       = var.fqdn
    node_id                    = var.node_id
    wg_address                 = var.wg_address
    peers                      = local.retry_peers
    host                       = var.host
    public_listener_enabled    = var.public_listener_enabled
    metrics_auth_field_enabled = var.metrics_auth_field_enabled
  })

  # /etc/hosts の管理ブロック(自分と全ピアの fqdn を、WireGuard の IP に向ける)
  hosts_lines   = distinct(concat([for p in var.peers : "${p.address} ${p.fqdn}"], ["${var.wg_address} ${var.fqdn}"]))
  hosts_entries = join("", [for l in local.hosts_lines : "${l}\n"])

  # Cloudflare の資格情報(certbot の dns-cloudflare 用の ini)。内容は STAGE_DIR 経由で渡し、コマンドラインには載せない
  cloudflare_ini = "dns_cloudflare_api_token = ${var.cloudflare_api_token}\n"

  service_unit = <<-UNIT
    [Unit]
    Description=OpenBao (raft, ${var.node_id})
    Documentation=https://openbao.org/docs/
    After=network-online.target ${join(" ", var.after_units)}
    Wants=network-online.target ${join(" ", var.after_units)}

    [Service]
    Type=simple
    User=openbao
    Group=openbao
    ExecStart=/usr/local/bin/bao server -config=/etc/openbao/openbao.hcl
    ExecReload=/bin/kill -HUP $MAINPID
    KillSignal=SIGTERM
    Restart=on-failure
    RestartSec=5
    TimeoutStopSec=60

    # bao CLI 用: 同じノード上の bao CLI が https://127.0.0.1:8200 に接続するための環境変数
    # BAO_ADDR は OpenBao クライアントが接続先として使う。localhost への TLS 接続は
    # BAO_TLS_SERVER_NAME で証明書の検証名とSNIにFQDNを指定する(CA検証は維持)
    Environment="BAO_ADDR=https://127.0.0.1:8200"
    Environment="BAO_TLS_SERVER_NAME=${var.fqdn}"

    # 権限の縮小(ホストを侵害されたときの被害を抑える)
    NoNewPrivileges=yes
    ProtectSystem=strict
    ProtectHome=yes
    PrivateTmp=yes
    PrivateDevices=yes
    ProtectKernelTunables=yes
    ProtectKernelModules=yes
    ProtectKernelLogs=yes
    ProtectControlGroups=yes
    ProtectClock=yes
    ProtectHostname=yes
    RestrictSUIDSGID=yes
    RestrictRealtime=yes
    RestrictNamespaces=yes
    LockPersonality=yes
    MemoryDenyWriteExecute=yes
    RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
    SystemCallArchitectures=native
    SystemCallFilter=@system-service
    UMask=0077

    # core dump に秘密が出ないよう無効化。OpenBao 2.x は mlock をやめたので、ケーパビリティは持たせない(空 = 全て落とす)
    LimitCORE=0
    LimitNOFILE=65536
    CapabilityBoundingSet=

    # メモリの上限(RAM が少ないホスト向け。空なら設定しない)
    ${var.memory_high != "" ? "MemoryHigh=${var.memory_high}" : "# MemoryHigh は未設定"}
    ${var.memory_max != "" ? "MemoryMax=${var.memory_max}" : "# MemoryMax は未設定"}

    # ProtectSystem=strict のもとで書けるのは /var/lib/openbao だけ(StateDirectory が例外として開ける)
    StateDirectory=openbao
    StateDirectoryMode=0700

    # 監査ログ(audit device の file)の置き場所。ProtectSystem=strict のもとでは /var/log は読み取り専用なので、
    # LogsDirectory で、/var/log/openbao だけを書き込み可にする(作成と所有者は systemd が行う)
    LogsDirectory=openbao
    LogsDirectoryMode=0750

    [Install]
    WantedBy=multi-user.target
    UNIT

  # 監査ログのローテーション。OpenBao の audit file は SIGHUP で開き直すので、postrotate で reload する(= SIGHUP。Unseal の状態は変わらない)
  logrotate_conf = <<-LR
    /var/log/openbao/audit.log {
        daily
        rotate 14
        compress
        delaycompress
        missingok
        notifempty
        create 0600 openbao openbao
        postrotate
            /bin/systemctl reload openbao >/dev/null 2>&1 || true
        endscript
    }
    LR

  # Sealed の通知(issue #444)。URL が空なら、何も入れない(SEALED_ALERT=0 で、入れていたものを外す)
  sealed_alert_enabled = var.sealed_alert_webhook_url != ""
  sealed_alert_script  = file("${path.module}/files/openbao-sealed-alert.sh")

  # URL は 0600 root の env ファイルにだけ置く(unit やコマンドラインには載せない)
  sealed_alert_env = <<-ENV
    DISCORD_WEBHOOK_URL=${var.sealed_alert_webhook_url}
    FQDN=${var.fqdn}
    REMIND_SEC=${var.sealed_alert_remind_seconds}
    ENV

  sealed_alert_service = <<-UNIT
    [Unit]
    Description=OpenBao の Sealed を確認し、Discord に通知する
    After=openbao.service

    [Service]
    Type=oneshot
    EnvironmentFile=/etc/openbao/sealed-alert.env
    ExecStart=/usr/local/bin/openbao-sealed-alert
    StateDirectory=openbao-sealed-alert
    DynamicUser=yes
    NoNewPrivileges=yes
    ProtectSystem=strict
    ProtectHome=yes
    PrivateTmp=yes
    UNIT

  sealed_alert_timer = <<-UNIT
    [Unit]
    Description=OpenBao の Sealed の確認(${var.sealed_alert_interval} ごと)

    [Timer]
    OnBootSec=2min
    OnUnitActiveSec=${var.sealed_alert_interval}
    AccuracySec=10s

    [Install]
    WantedBy=timers.target
    UNIT

  stage = "/home/${var.ssh_user}/.openbao-node-stage"

  # remote-exec の inline は、シバンなしで転送され、dash で動いてしまうため、シバン付きのスクリプトを bash で実行する
  # (node-exporter / journald-limit モジュールと同じ理由)。
  setup_script = file("${path.module}/files/openbao-node-setup.sh")
}

locals {
  openbao_node_secret_dir          = "/dev/shm/openbao-node-secrets"
  openbao_node_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
  openbao_node_sudo_wrapper        = <<-SCRIPT
    #!/bin/bash
    exec sudo -S -p '' "$@" < /dev/shm/openbao-node-secrets/sudo-pass
  SCRIPT
}

resource "null_resource" "openbao_node" {
  triggers = {
    host                 = var.host
    node_id              = var.node_id
    openbao_version      = var.openbao_version
    deb_sha256           = var.openbao_deb_sha256
    config_sha           = sha256(local.config)
    unit_sha             = sha256(local.service_unit)
    logrotate_sha        = sha256(local.logrotate_conf)
    setup_sha            = sha256(local.setup_script)
    wipe_data_on_failure = tostring(var.wipe_data_on_failure)
    fqdn                 = var.fqdn
    acme_email           = var.acme_email
    acme_staging         = tostring(var.acme_staging)
    # トークンの変更で、資格情報の ini を置き直す。トークン本体ではなくハッシュだけを trigger に入れる
    cloudflare_ini_sha = sha256(local.cloudflare_ini)
    hosts_sha          = sha256(local.hosts_entries)
    # 通知の URL はハッシュだけを trigger に入れる。入れ替え・有効/無効の切り替えで、置き直す
    sealed_alert_env_sha = sha256(local.sealed_alert_env)
    sealed_alert_sha     = sha256("${local.sealed_alert_script}${local.sealed_alert_service}${local.sealed_alert_timer}")
    sealed_alert_enabled = tostring(local.sealed_alert_enabled)
  }

  lifecycle {
    precondition {
      condition     = can(regex("^[0-9a-f]{64}$", var.openbao_deb_sha256))
      error_message = "openbao_deb_sha256 に、公式の .deb の SHA256(64 桁の 16 進)を設定すること。"
    }
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.openbao_node_secret_stage_script
    destination = "/tmp/openbao-node-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.openbao_node_secret_dir} bash /tmp/openbao-node-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.openbao_node_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.openbao_node_sudo_wrapper
    destination = "/tmp/openbao-node-sudo.sh"
  }


  provisioner "remote-exec" {
    inline = ["install -d -m 0700 ${local.stage}"]
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "${local.stage}/openbao-node-setup.sh"
  }

  provisioner "file" {
    content     = local.config
    destination = "${local.stage}/openbao.hcl"
  }

  provisioner "file" {
    content     = local.service_unit
    destination = "${local.stage}/openbao.service"
  }

  provisioner "file" {
    content     = local.cloudflare_ini
    destination = "${local.stage}/cloudflare.ini"
  }

  provisioner "file" {
    content     = local.hosts_entries
    destination = "${local.stage}/hosts.entries"
  }

  provisioner "file" {
    content     = local.logrotate_conf
    destination = "${local.stage}/openbao.logrotate"
  }

  provisioner "file" {
    content     = local.sealed_alert_script
    destination = "${local.stage}/openbao-sealed-alert.sh"
  }

  provisioner "file" {
    content     = local.sealed_alert_env
    destination = "${local.stage}/sealed-alert.env"
  }

  provisioner "file" {
    content     = local.sealed_alert_service
    destination = "${local.stage}/openbao-sealed-alert.service"
  }

  provisioner "file" {
    content     = local.sealed_alert_timer
    destination = "${local.stage}/openbao-sealed-alert.timer"
  }

  provisioner "remote-exec" {
    inline = [
      "bash /tmp/openbao-node-sudo.sh env OPENBAO_VERSION='${var.openbao_version}' DEB_URL='${local.deb_url}' DEB_SHA256='${var.openbao_deb_sha256}' STAGE_DIR='${local.stage}' WIPE_DATA_ON_FAILURE='${var.wipe_data_on_failure ? 1 : 0}' FQDN='${var.fqdn}' ACME_EMAIL='${var.acme_email}' ACME_STAGING='${var.acme_staging ? 1 : 0}' SEALED_ALERT='${local.sealed_alert_enabled ? 1 : 0}' bash ${local.stage}/openbao-node-setup.sh",
    ]
  }
  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.openbao_node_secret_dir} bash /tmp/openbao-node-secret-stage.sh clean; rm -f /tmp/openbao-node-sudo.sh /tmp/openbao-node-secret-stage.sh",
    ]
  }

}
