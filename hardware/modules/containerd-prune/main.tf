# containerd の未使用イメージを定期削除する(kigawa-net/infra#668)。
locals {
  service_unit = <<-UNIT
    [Unit]
    Description=Prune unused containerd images

    [Service]
    Type=oneshot
    ExecStart=/usr/bin/crictl rmi --prune
    UNIT

  timer_unit = <<-UNIT
    [Unit]
    Description=Periodic containerd image prune

    [Timer]
    OnCalendar=${var.schedule}
    Persistent=true

    [Install]
    WantedBy=timers.target
    UNIT

  units_hash = sha256("${local.service_unit}${local.timer_unit}")

  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    install -m 0644 /tmp/containerd-image-prune.service /etc/systemd/system/containerd-image-prune.service
    install -m 0644 /tmp/containerd-image-prune.timer   /etc/systemd/system/containerd-image-prune.timer
    rm -f /tmp/containerd-image-prune.service /tmp/containerd-image-prune.timer

    if ! command -v crictl >/dev/null 2>&1; then
      apt-get install -y cri-tools
    fi
    if [ ! -f /etc/crictl.yaml ]; then
      printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\n' > /etc/crictl.yaml
    fi

    systemctl daemon-reload
    systemctl enable containerd-image-prune.timer

    ${var.prune_on_install ? "/usr/bin/crictl rmi --prune || true" : "true"}

    systemctl restart containerd-image-prune.timer

    echo "rootfs: $(df -h / | tail -1)"
    echo "next run: $(systemctl list-timers containerd-image-prune.timer --no-pager 2>/dev/null | sed -n 2p)"
  SCRIPT
}

locals {
  prune_secret_dir          = "/dev/shm/containerd-prune-secrets"
  prune_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "containerd_prune" {
  triggers = {
    host             = var.host
    schedule         = var.schedule
    prune_on_install = tostring(var.prune_on_install)
    units_hash       = local.units_hash
    script_hash      = sha256(local.setup_script)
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
    content     = local.service_unit
    destination = "/tmp/containerd-image-prune.service"
  }

  provisioner "file" {
    content     = local.timer_unit
    destination = "/tmp/containerd-image-prune.timer"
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
