# ufw を使わないホスト(control-plane など)で、EasyTier の Overlay からの受信を、iptables で許可リスト制にする(設計書 §7)。
# ufw が無効なホストでは、modules/easytier の overlay_firewall(ufw)は何も遮断しないため、こちらを使う。
# ルールは easytier.service の ExecStartPost(apply)/ ExecStopPost(remove)に結びつく。再起動後も残り、tunnel が無いときは外れる。
# modules/easytier とは別のモジュールにしてある(共有モジュールを変えると、それを使う全ノードが plan / apply の対象になるため)。
# easytier より先に適用すること(送信元アドレスで絞るので interface は要らず、Overlay が上がる前に遮断が入る)。
locals {
  overlay_firewall_secret_dir          = "/dev/shm/overlay-firewall-secrets"
  overlay_firewall_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "overlay_firewall" {
  triggers = {
    host          = var.host
    overlay_cidr  = var.overlay_cidr
    overlay_allow = join(",", var.overlay_allow)
    snat_source   = var.snat_source_cidr
    snat_iface    = var.snat_iface
    exempt_ifaces = join(" ", var.exempt_ifaces)
    script        = filesha256("${path.module}/files/overlay-fw-iptables.sh")
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.overlay_firewall_secret_stage_script
    destination = "/tmp/overlay-firewall-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.overlay_firewall_secret_dir} bash /tmp/overlay-firewall-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.overlay_firewall_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    source      = "${path.module}/files/overlay-fw-iptables.sh"
    destination = "/tmp/overlay-fw-iptables.sh"
  }

  provisioner "remote-exec" {
    inline = [
      # root で接続するノードは sudo を使わず直接実行する。root でなければ sudo -S。
      "run() { env OF_CIDR='${var.overlay_cidr}' OF_ALLOW='${join(" ", var.overlay_allow)}' OF_SNAT_SRC='${var.snat_source_cidr}' OF_SNAT_IFACE='${var.snat_iface}' OF_EXEMPT_IFACES='${join(" ", var.exempt_ifaces)}' bash /tmp/overlay-fw-iptables.sh; }; if [ \"$(id -u)\" -eq 0 ]; then run; rc=$?; SECRET_STAGE_DIR=${local.overlay_firewall_secret_dir} bash /tmp/overlay-firewall-secret-stage.sh clean; else sudo -S env SECRET_STAGE_DIR=${local.overlay_firewall_secret_dir} bash /tmp/overlay-firewall-secret-stage.sh run -- env OF_CIDR='${var.overlay_cidr}' OF_ALLOW='${join(" ", var.overlay_allow)}' OF_SNAT_SRC='${var.snat_source_cidr}' OF_SNAT_IFACE='${var.snat_iface}' OF_EXEMPT_IFACES='${join(" ", var.exempt_ifaces)}' bash /tmp/overlay-fw-iptables.sh; rc=$?; fi; rm -f /tmp/overlay-fw-iptables.sh /tmp/overlay-firewall-secret-stage.sh; exit $rc",
    ]
  }
}
