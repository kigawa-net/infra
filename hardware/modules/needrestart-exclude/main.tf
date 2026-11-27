locals {
  dropin = templatefile("${path.module}/files/needrestart-exclude.conf.tpl", {
    # . は正規表現のメタ文字で、@ は Perl の qr 内で配列を展開する。
    units_regex = [for unit in var.units : replace(replace(unit, ".", "\\."), "@", "\\@")]
  })
  setup_script = file("${path.module}/files/needrestart-exclude-setup.sh")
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
      "trap 'rm -f -- \"$setup\" \"$dropin\"' 0",
      "printf '%s\\n' '${replace(var.sudo_password, "'", "'\"'\"'")}' | sudo -S bash \"$setup\" / \"$dropin\"",
    ]
  }
}
