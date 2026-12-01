locals {
  dropin = templatefile("${path.module}/files/apt-daily-upgrade.timer.conf.tpl", {
    upgrade_time_utc = var.upgrade_time_utc
    randomized_delay = var.randomized_delay
  })
  setup_script        = file("${path.module}/files/apt-upgrade-window-setup.sh")
  secret_dir          = "/dev/shm/apt-upgrade-window-secrets"
  secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "apt_upgrade_window" {
  triggers = {
    host              = var.host
    upgrade_time_utc  = var.upgrade_time_utc
    randomized_delay  = var.randomized_delay
    dropin_hash       = sha256(local.dropin)
    setup_script_hash = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.secret_stage_script
    destination = "/tmp/apt-upgrade-window-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/apt-upgrade-window-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.dropin
    destination = "/tmp/apt-upgrade-window-${self.id}.conf"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/apt-upgrade-window-${self.id}.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "dropin=/tmp/apt-upgrade-window-${self.id}.conf",
      "setup=/tmp/apt-upgrade-window-${self.id}.sh",
      "trap 'rm -f -- \"$setup\" \"$dropin\"' 0",
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/apt-upgrade-window-secret-stage.sh run -- bash \"$setup\" / \"$dropin\" < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/apt-upgrade-window-secret-stage.sh; exit $rc",
    ]
  }
}
