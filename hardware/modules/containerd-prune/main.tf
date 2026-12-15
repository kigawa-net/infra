# containerd の未使用イメージを、rootfs が閾値を超えたときだけ削除する。
# 背景と方針は variables.tf のコメントを参照。
locals {
  prune_script = <<-SCRIPT
    #!/bin/bash
    # 管理: kigawa-net/infra (hardware/modules/containerd-prune)。手で書き換えない。
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    used=$(df --output=pcent / | tail -1 | tr -dc '0-9')
    echo "rootfs used: $${used}% (threshold: ${var.threshold_percent}%)"

    if [ "$${used}" -lt "${var.threshold_percent}" ]; then
      echo "below threshold, skip prune"
      exit 0
    fi

    echo "before: $(df -h / | tail -1)"
    # --prune は実行中のコンテナが使っているイメージを消さない
    /usr/bin/crictl rmi --prune || true
    echo "after:  $(df -h / | tail -1)"
  SCRIPT

  service_unit = <<-UNIT
    [Unit]
    Description=Prune unused containerd images when the rootfs is filling up

    [Service]
    Type=oneshot
    ExecStart=/usr/local/sbin/containerd-prune.sh
    UNIT

  timer_unit = <<-UNIT
    [Unit]
    Description=Periodic check of containerd image usage

    [Timer]
    OnCalendar=${var.schedule}
    Persistent=true
    RandomizedDelaySec=300

    [Install]
    WantedBy=timers.target
    UNIT

  units_hash = sha256("${local.service_unit}${local.timer_unit}")
}

locals {
  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    install -m 0755 /tmp/containerd-prune.sh /usr/local/sbin/containerd-prune.sh
    install -m 0644 /tmp/containerd-prune.service /etc/systemd/system/containerd-prune.service
    install -m 0644 /tmp/containerd-prune.timer   /etc/systemd/system/containerd-prune.timer
    rm -f /tmp/containerd-prune.sh /tmp/containerd-prune.service /tmp/containerd-prune.timer

    if ! command -v crictl >/dev/null 2>&1; then
      apt-get update -qq || true
      DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get install -y -qq cri-tools
    fi
    if [ ! -f /etc/crictl.yaml ]; then
      printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\n' > /etc/crictl.yaml
    fi

    # 旧版(毎日 18:00 に無条件で prune していた timer)が残っていれば止める。
    # 2026-12-14 の初版はこの名前で入れており、二重に走らせない。
    systemctl disable --now containerd-image-prune.timer 2>/dev/null || true
    rm -f /etc/systemd/system/containerd-image-prune.service /etc/systemd/system/containerd-image-prune.timer

    systemctl daemon-reload
    systemctl enable containerd-prune.timer
    ${var.prune_on_install ? "/usr/local/sbin/containerd-prune.sh || true" : "true"}
    systemctl restart containerd-prune.timer

    echo "rootfs: $(df -h / | tail -1)"
    echo "next run: $(systemctl list-timers containerd-prune.timer --no-pager 2>/dev/null | sed -n 2p)"
  SCRIPT
}

locals {
  prune_secret_dir          = "/dev/shm/containerd-prune-secrets"
  prune_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "containerd_prune" {
  triggers = {
    host              = var.host
    schedule          = var.schedule
    threshold_percent = tostring(var.threshold_percent)
    prune_on_install  = tostring(var.prune_on_install)
    units_hash        = local.units_hash
    script_hash       = sha256("${local.prune_script}${local.setup_script}")
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.prune_secret_stage_script
    destination = "/tmp/prune-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.prune_secret_dir} bash /tmp/prune-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.prune_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.prune_script
    destination = "/tmp/containerd-prune.sh"
  }

  provisioner "file" {
    content     = local.service_unit
    destination = "/tmp/containerd-prune.service"
  }

  provisioner "file" {
    content     = local.timer_unit
    destination = "/tmp/containerd-prune.timer"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/containerd-prune-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.prune_secret_dir} bash /tmp/prune-secret-stage.sh run -- bash /tmp/containerd-prune-setup.sh < ${local.prune_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/containerd-prune-setup.sh /tmp/prune-secret-stage.sh; exit $rc",
    ]
  }
}
