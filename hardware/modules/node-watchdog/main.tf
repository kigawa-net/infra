# ソフトウェアウォッチドッグ(softdog + systemd)で、ハードハング時の自動復旧を行う(kigawa-net/infra#669)。
locals {
  # /etc/systemd/system.conf.d/ に置く drop-in。本体の system.conf は触らない。
  dropin = <<-CONF
    [Manager]
    RuntimeWatchdogSec=${var.runtime_watchdog_sec}
    RebootWatchdogSec=${var.reboot_watchdog_sec}
    ShutdownWatchdogSec=${var.reboot_watchdog_sec}
    CONF

  dropin_hash = sha256(local.dropin)

  # remote-exec の inline は、シバンなしで転送され、dash で動いてしまうため、シバン付きのスクリプトを、bash で明示的に実行する
  # (journald-limit モジュールと同じ理由)。
  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    # softdog(ソフトウェア watchdog)を常時ロードする。HW watchdog が無くても動く。
    printf 'softdog\n' > /etc/modules-load.d/softdog.conf
    modprobe softdog || true

    install -d -m 0755 /etc/systemd/system.conf.d
    install -m 0644 /tmp/10-watchdog.conf /etc/systemd/system.conf.d/10-watchdog.conf
    rm -f /tmp/10-watchdog.conf

    # 設定を読み込ませる。watchdog デバイスの open は次回起動時から有効になる。
    # 既にハングしているノードを直すものではないため、再起動はしない。
    systemctl daemon-reload

    echo "watchdog: $(cat /proc/sys/kernel/watchdog 2>/dev/null || echo '(lockup detector n/a)')"
    echo "  /dev/watchdog: $(ls -la /dev/watchdog 2>/dev/null || echo '(次回起動時に作成)')"
    echo "  有効な設定: $(systemd-analyze cat-config systemd/system.conf 2>/dev/null | grep -E '^(Runtime|Reboot|Shutdown)WatchdogSec' | tr '\n' ' ')"
  SCRIPT
}

locals {
  watchdog_secret_dir          = "/dev/shm/node-watchdog-secrets"
  watchdog_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "node_watchdog" {
  triggers = {
    host              = var.host
    runtime_watchdog  = var.runtime_watchdog_sec
    reboot_watchdog   = var.reboot_watchdog_sec
    dropin_hash       = local.dropin_hash
    setup_script_hash = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.watchdog_secret_stage_script
    destination = "/tmp/watchdog-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.watchdog_secret_dir} bash /tmp/watchdog-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.watchdog_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.dropin
    destination = "/tmp/10-watchdog.conf"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/node-watchdog-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.watchdog_secret_dir} bash /tmp/watchdog-secret-stage.sh run -- bash /tmp/node-watchdog-setup.sh < ${local.watchdog_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/node-watchdog-setup.sh /tmp/watchdog-secret-stage.sh; exit $rc",
    ]
  }
}
