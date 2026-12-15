# ノードのメモリ枯渇でハングする前に、太ったプロセスを 1 つ落とす(earlyoom)。
# 背景と方針は variables.tf のコメントを参照。
locals {
  # Debian/Ubuntu の earlyoom は EnvironmentFile=/etc/default/earlyoom を読む。
  defaults_file = <<-EOF
    # 管理: kigawa-net/infra (hardware/modules/node-earlyoom)。手で書き換えない。
    EARLYOOM_ARGS="-m ${var.min_mem_percent} -s ${var.min_swap_percent} -r 60 --avoid '${var.avoid_regex}' --prefer '${var.prefer_regex}'"
  EOF

  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    # パッケージを先に入れる。順序を逆にすると、パッケージが持つ
    # /etc/default/earlyoom と衝突して dpkg が conffile の確認待ちで止まる
    # (2026-12-14 の初回 apply がこれで失敗した)。
    if ! dpkg -s earlyoom 2>/dev/null | grep -q '^Status: install ok installed'; then
      apt-get update -qq || true
      DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a \
        apt-get install -y -qq \
          -o Dpkg::Options::=--force-confold \
          -o Dpkg::Options::=--force-confdef earlyoom || {
          # 前回の apply が configure 途中で落ちている場合は、ここで立て直す
          DEBIAN_FRONTEND=noninteractive dpkg --force-confold --configure -a
        }
    fi

    # 引数はパッケージの conffile をそのまま上書きする(force-confold で守るのは
    # あくまでパッケージ側の既定値なので、こちらが最後に書けばよい)。
    install -m 0644 /tmp/earlyoom.defaults /etc/default/earlyoom
    rm -f /tmp/earlyoom.defaults

    # 既定の unit は EnvironmentFile を読む。パッケージ更新で unit が変わっても
    # 引数は /etc/default/earlyoom 側に置いているので影響を受けない。
    systemctl daemon-reload
    systemctl enable earlyoom
    systemctl restart earlyoom
    sleep 2

    echo "earlyoom: $(systemctl is-active earlyoom)"
    grep '^EARLYOOM_ARGS' /etc/default/earlyoom
    free -m | sed -n '1,3p'
    # 起動直後のログ(落とした実績がある場合はここに出る)
    journalctl -u earlyoom -n 3 --no-pager 2>/dev/null || true

    systemctl is-active --quiet earlyoom
  SCRIPT
}

locals {
  protect_secret_dir          = "/dev/shm/node-earlyoom-secrets"
  protect_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "node_earlyoom" {
  triggers = {
    host        = var.host
    defaults    = sha256(local.defaults_file)
    script_hash = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.protect_secret_stage_script
    destination = "/tmp/earlyoom-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.protect_secret_dir} bash /tmp/earlyoom-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.protect_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.defaults_file
    destination = "/tmp/earlyoom.defaults"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/earlyoom-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.protect_secret_dir} bash /tmp/earlyoom-secret-stage.sh run -- bash /tmp/earlyoom-setup.sh < ${local.protect_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/earlyoom-setup.sh /tmp/earlyoom-secret-stage.sh; exit $rc",
    ]
  }
}
