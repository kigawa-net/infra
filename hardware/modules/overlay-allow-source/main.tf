# EasyTier の Overlay の特定の送信元からの TCP を、iptables の INPUT の先頭で許可する(CI のサブネットプロキシ経由の SSH 用)。
# modules/overlay-firewall(共有モジュール)は変えない。変えると、それを使う全ノードが plan / apply の対象になるため(gre-overlay-tunnel と同じ方針)。
# sources が空(既定)なら、何もしない。
locals {
  overlay_allow_source_secret_dir          = "/dev/shm/overlay-allow-source-secrets"
  overlay_allow_source_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "overlay_allow_source" {
  count = length(var.sources) > 0 ? 1 : 0

  triggers = {
    host    = var.host
    sources = join(" ", var.sources)
    script  = filesha256("${path.module}/files/overlay-allow-source.sh")
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.overlay_allow_source_secret_stage_script
    destination = "/tmp/overlay-allow-source-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.overlay_allow_source_secret_dir} bash /tmp/overlay-allow-source-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.overlay_allow_source_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    source      = "${path.module}/files/overlay-allow-source.sh"
    destination = "/tmp/overlay-allow-source.sh"
  }

  provisioner "remote-exec" {
    inline = [
      # root で接続するノードは sudo を使わず直接実行する。root でなければ sudo -S。
      "run() { env OA_SOURCES='${join(" ", var.sources)}' bash /tmp/overlay-allow-source.sh; }; if [ \"$(id -u)\" -eq 0 ]; then run; rc=$?; SECRET_STAGE_DIR=${local.overlay_allow_source_secret_dir} bash /tmp/overlay-allow-source-secret-stage.sh clean; else sudo -S env SECRET_STAGE_DIR=${local.overlay_allow_source_secret_dir} bash /tmp/overlay-allow-source-secret-stage.sh run -- env OA_SOURCES='${join(" ", var.sources)}' bash /tmp/overlay-allow-source.sh; rc=$?; fi; rm -f /tmp/overlay-allow-source-secret-stage.sh; exit $rc",
    ]
  }
}
