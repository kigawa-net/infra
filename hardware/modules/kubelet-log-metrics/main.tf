# kubelet / containerd ログの件数を、node_exporter の textfile collector に書き出す。
#
# 2026-10-02 の worker5 障害では、containerd の boltdb に sandbox 予約が残り、
# kubelet ログに "is reserved for" が 23626 回、containerd ログに "failed to delete task" が 8734 回出た。
# ログ基盤が無かったため、node_exporter の textfile に 1 分毎の systemd timer で件数を書く (2026-12-28、worker5)。
#
# 前提: node-exporter モジュールで textfile_directory を指定して、node_exporter に
# --collector.textfile.directory を渡しておくこと。Prometheus 側は ScrapeConfig
# (kigawa-net/infra の platform/monitoring/cluster-health/worker5-host-kubelet-log.yml) で scrape する。

locals {
  script = file("${path.module}/files/kubelet-log-metrics.sh")

  service_unit = <<-UNIT
    [Unit]
    Description=Count kubelet/containerd log errors into node_exporter textfile
    After=node_exporter.service

    [Service]
    Type=oneshot
    Environment=TEXTFILE_DIR=${var.textfile_directory}
    ExecStart=/usr/local/bin/kubelet-log-metrics.sh
    UNIT

  timer_unit = <<-UNIT
    [Unit]
    Description=Run kubelet-log-metrics every minute

    [Timer]
    OnBootSec=60s
    OnUnitActiveSec=60s
    AccuracySec=5s
    Persistent=true

    [Install]
    WantedBy=timers.target
    UNIT

  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    install -d -m 0755 ${var.textfile_directory}
    install -m 0755 /tmp/kubelet-log-metrics.sh /usr/local/bin/kubelet-log-metrics.sh
    install -m 0644 /tmp/kubelet-log-metrics.service /etc/systemd/system/kubelet-log-metrics.service
    install -m 0644 /tmp/kubelet-log-metrics.timer /etc/systemd/system/kubelet-log-metrics.timer

    systemctl daemon-reload
    systemctl enable --now kubelet-log-metrics.timer
    systemctl restart kubelet-log-metrics.service

    echo "kubelet-log-metrics timer: $(systemctl is-active kubelet-log-metrics.timer)"
    echo "textfile: $(cat ${var.textfile_directory}/kubelet_log.prom 2>/dev/null | grep -v '^#' | tr '\n' ' ')"
    SCRIPT
}

locals {
  kubelet_log_secret_dir          = "/dev/shm/kubelet-log-metrics-secrets"
  kubelet_log_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "kubelet_log_metrics" {
  triggers = {
    host               = var.host
    textfile_directory = var.textfile_directory
    script_hash        = sha256(local.script)
    service_hash       = sha256(local.service_unit)
    timer_hash         = sha256(local.timer_unit)
    setup_script_hash  = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.kubelet_log_secret_stage_script
    destination = "/tmp/kubelet-log-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.kubelet_log_secret_dir} bash /tmp/kubelet-log-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.kubelet_log_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.script
    destination = "/tmp/kubelet-log-metrics.sh"
  }

  provisioner "file" {
    content     = local.service_unit
    destination = "/tmp/kubelet-log-metrics.service"
  }

  provisioner "file" {
    content     = local.timer_unit
    destination = "/tmp/kubelet-log-metrics.timer"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/kubelet-log-metrics-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.kubelet_log_secret_dir} bash /tmp/kubelet-log-secret-stage.sh run -- bash /tmp/kubelet-log-metrics-setup.sh < ${local.kubelet_log_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/kubelet-log-metrics.sh /tmp/kubelet-log-metrics.service /tmp/kubelet-log-metrics.timer /tmp/kubelet-log-metrics-setup.sh /tmp/kubelet-log-secret-stage.sh; exit $rc",
    ]
  }
}
