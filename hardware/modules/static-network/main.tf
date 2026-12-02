# ノードの NIC に、固定のアドレスとデフォルト経路を足す(networkd のドロップイン。kigawa-net/infra#317、files/static-network.sh)。
#
# k8s-worker1 は、DHCP が付けていた 192.168.1.228 とデフォルト経路が、DHCP の停止で消え、kubelet が API サーバーに届かず NotReady になった。
# DHCP に依存しないよう、固定にする。netplan の YAML は触らない(/etc/systemd/network/10-netplan-<NIC>.network.d/ にドロップインを置く)。
# 冪等。反映の後に、アドレスと経路が付いたことを確認し、付かなければ、戻して失敗する。

locals {
  script = file("${path.module}/files/static-network.sh")
}

locals {
  static_network_secret_dir          = "/dev/shm/static-network-secrets"
  static_network_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "static_network" {
  triggers = {
    host        = var.host
    interface   = var.interface
    address     = var.address
    gateway     = var.gateway
    script_hash = sha256(local.script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.static_network_secret_stage_script
    destination = "/tmp/static-network-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.static_network_secret_dir} bash /tmp/static-network-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.static_network_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.script
    destination = "/tmp/static-network.sh"
  }

  # remote-exec の inline は dash で動くので、シバン付きのスクリプトを、bash で明示的に実行する(他のモジュールと同じ)。
  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.static_network_secret_dir} bash /tmp/static-network-secret-stage.sh run -- env IFACE='${var.interface}' ADDRESS='${var.address}' GATEWAY='${var.gateway}' bash /tmp/static-network.sh < ${local.static_network_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/static-network.sh /tmp/static-network-secret-stage.sh; exit $rc",
    ]
  }
}
