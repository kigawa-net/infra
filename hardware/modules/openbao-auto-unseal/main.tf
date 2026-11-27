# OpenBao の起動時自動 unseal(Shamir のまま)
#
# 目的: ノードが再起動して Sealed になっても、人手を待たずに戻す。seal 方式は変えない
# (Auto Unseal ではない)。設計と経緯は docs/openbao-auto-unseal.md。
#
# この module は unit とスクリプトを入れて enable するだけで、OpenBao には触れない
# (再起動しない)。鍵は Terraform を通さない(手動で keys.d に置く)。
locals {
  unit = templatefile("${path.module}/files/openbao-auto-unseal.service.tpl", {
    fqdn = var.fqdn
  })
  script = file("${path.module}/files/openbao-auto-unseal.sh")
}

resource "null_resource" "openbao_auto_unseal" {
  triggers = {
    host        = var.host
    fqdn        = var.fqdn
    unit_hash   = sha256(local.unit)
    script_hash = sha256(local.script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.script
    destination = "/tmp/openbao-auto-unseal-${self.id}.sh"
  }

  provisioner "file" {
    content     = local.unit
    destination = "/tmp/openbao-auto-unseal-${self.id}.service"
  }

  provisioner "file" {
    content     = file("${path.module}/files/openbao-auto-unseal-setup.sh")
    destination = "/tmp/openbao-auto-unseal-${self.id}-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "script=/tmp/openbao-auto-unseal-${self.id}.sh",
      "unit=/tmp/openbao-auto-unseal-${self.id}.service",
      "setup=/tmp/openbao-auto-unseal-${self.id}-setup.sh",
      "trap 'rm -f -- \"$script\" \"$unit\" \"$setup\"' 0",
      "printf '%s\\n' '${replace(var.sudo_password, "'", "'\"'\"'")}' | sudo -S bash \"$setup\" \"$script\" \"$unit\"",
    ]
  }
}
