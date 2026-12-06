locals {
  dropin = templatefile("${path.module}/files/needrestart-exclude.conf.tpl", {
    # . は正規表現のメタ文字で、@ は Perl の qr 内で配列を展開する。
    units_regex = [for unit in var.units : replace(replace(unit, ".", "\\."), "@", "\\@")]
  })
  setup_script = file("${path.module}/files/needrestart-exclude-setup.sh")
}

locals {
  needrestart_exclude_secret_dir          = "/dev/shm/needrestart-exclude-secrets"
  needrestart_exclude_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "needrestart_exclude" {
  triggers = {
    host        = var.host
    units       = join(",", var.units)
    dropin_hash = sha256(local.dropin)
    setup_hash  = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.needrestart_exclude_secret_stage_script
    destination = "/tmp/needrestart-exclude-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.needrestart_exclude_secret_dir} bash /tmp/needrestart-exclude-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.needrestart_exclude_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.dropin
    destination = "/tmp/needrestart-exclude-${self.id}.conf"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/needrestart-exclude-${self.id}.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "dropin=/tmp/needrestart-exclude-${self.id}.conf",
      "setup=/tmp/needrestart-exclude-${self.id}.sh",
      "trap 'rm -f -- \"$setup\" \"$dropin\" /tmp/needrestart-exclude-secret-stage.sh' 0",
      "sudo -S env SECRET_STAGE_DIR=${local.needrestart_exclude_secret_dir} bash /tmp/needrestart-exclude-secret-stage.sh run -- bash \"$setup\" / \"$dropin\" < ${local.needrestart_exclude_secret_dir}/sudo-pass",
    ]
  }
}
