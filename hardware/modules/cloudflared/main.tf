# cloudflared(OpenBao の tunnel connector)をノードに入れる(#469 Phase 2 設計 §1)。
#
# - credentials(JSON)・config.yml・systemd unit を置き、connector を起動する。
#   ingress はノード側に持つ(Tunnel は config_src=local)。裏側は各ノードの loopback の
#   OpenBao、originServerName はノードの FQDN(証明書の SAN と一致させる)。
# - SSH は root 前提。sudo パスワードは使わない(/etc/cloudflared を自分で作る)。
# - tunnel secret は provisioner の content として state に入る(sudo_password と同じ扱い)。
#   git にも BWS にも置かない。Tunnel 自体は hardware/cloudflare が持ち、
#   root が terraform_remote_state で読み込んでこの module に渡す。

locals {
  binary_path = "/usr/local/bin/cloudflared"
  config_path = "/etc/cloudflared/config.yml"
  unit_path   = "/etc/systemd/system/cloudflared.service"
  # credentials は tunnel id をファイル名に入れる(同じ Tunnel を2台で共有する)
  credentials_path = "/etc/cloudflared/${var.tunnel_id}.json"
  binary_url       = "https://github.com/cloudflare/cloudflared/releases/download/${var.cloudflared_version}/cloudflared-linux-amd64"

  credentials = jsonencode({
    AccountTag   = var.account_id
    TunnelID     = var.tunnel_id
    TunnelSecret = var.tunnel_secret
  })

  config = templatefile("${path.module}/files/config.yml.tpl", {
    tunnel_id        = var.tunnel_id
    credentials_path = local.credentials_path
    hostname         = var.hostname
    origin           = var.origin
    fqdn             = var.fqdn
  })

  unit = templatefile("${path.module}/files/cloudflared.service.tpl", {
    binary_path = local.binary_path
    config_path = local.config_path
  })

  setup_script = file("${path.module}/files/cloudflared-setup.sh")
}

resource "null_resource" "cloudflared" {
  triggers = {
    host       = var.host
    tunnel_id  = var.tunnel_id
    version    = var.cloudflared_version
    binary_sha = var.cloudflared_sha256
    hostname   = var.hostname
    fqdn       = var.fqdn
    origin     = var.origin

    config_sha = sha256(local.config)
    unit_sha   = sha256(local.unit)
    setup_sha  = sha256(local.setup_script)
    # 秘密そのものではなくハッシュだけを trigger に(sudo_password と同じ扱い)
    credentials_sha = sha256(local.credentials)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.credentials
    destination = "/tmp/cloudflared-credentials.json"
  }

  provisioner "file" {
    content     = local.config
    destination = "/tmp/cloudflared-config.yml"
  }

  provisioner "file" {
    content     = local.unit
    destination = "/tmp/cloudflared.service"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/cloudflared-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "trap 'rm -f /tmp/cloudflared-credentials.json /tmp/cloudflared-config.yml /tmp/cloudflared.service /tmp/cloudflared-setup.sh' 0",
      "bash /tmp/cloudflared-setup.sh '${local.binary_url}' '${var.cloudflared_sha256}' /tmp/cloudflared-credentials.json /tmp/cloudflared-config.yml /tmp/cloudflared.service '${var.tunnel_id}'",
    ]
  }
}
