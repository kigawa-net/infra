locals {
  dropin = templatefile("${path.module}/files/apt-daily-upgrade.timer.conf.tpl", {
    upgrade_time_utc = var.upgrade_time_utc
    randomized_delay = var.randomized_delay
  })
  setup_script = file("${path.module}/files/apt-upgrade-window-setup.sh")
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
      "printf '%s\\n' '${replace(var.sudo_password, "'", "'\"'\"'")}' | sudo -S bash \"$setup\" / \"$dropin\"",
    ]
  }
}
