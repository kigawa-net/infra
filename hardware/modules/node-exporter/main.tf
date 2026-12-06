locals {
  service_unit = <<-UNIT
    [Unit]
    Description=Prometheus Node Exporter
    After=network.target

    [Service]
    User=node_exporter
    Group=node_exporter
    Type=simple
    ExecStart=/usr/local/bin/node_exporter --web.listen-address=${var.listen_address}${var.textfile_directory != "" ? " --collector.textfile.directory=${var.textfile_directory}" : ""}
    Restart=on-failure

    [Install]
    WantedBy=multi-user.target
    UNIT

  # remote-execのinline配列はシバンなしでscriptを転送されるため、SSHのexecがENOEXECで
  # /bin/sh(dash)にフォールバックしてしまい、bash専用の`pipefail`が構文エラーになる。
  # wireguard/k8s-control-planeモジュールと同様に、シバン付きスクリプトを転送して
  # `sudo bash <script>`で明示的にbash実行することでこれを回避する。
  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    id node_exporter &>/dev/null || useradd --no-create-home --shell /bin/false node_exporter
    %{if var.textfile_directory != ""~}

    # textfile collector のディレクトリ。メトリクスのファイル(*.prom)は root が書き、node_exporter が読む
    install -d -m 0755 "${var.textfile_directory}"
    %{endif~}

    cd /tmp
    curl -fsSL https://github.com/prometheus/node_exporter/releases/download/v${var.node_exporter_version}/node_exporter-${var.node_exporter_version}.linux-amd64.tar.gz | tar xz
    install -m 755 node_exporter-${var.node_exporter_version}.linux-amd64/node_exporter /usr/local/bin/node_exporter
    rm -rf node_exporter-${var.node_exporter_version}.linux-amd64

    cp /tmp/node_exporter.service /etc/systemd/system/node_exporter.service
    rm -f /tmp/node_exporter.service

    systemctl daemon-reload
    systemctl enable --now node_exporter
    systemctl restart node_exporter
    SCRIPT
}

locals {
  node_exporter_secret_dir          = "/dev/shm/node-exporter-secrets"
  node_exporter_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "node_exporter" {
  # textfile_directory は、指定したときだけトリガーに入れる(入れると、指定していない他のノードまで、
  # トリガーのキーが増えて、再作成されてしまうため)。
  triggers = merge(
    {
      host           = var.host
      version        = var.node_exporter_version
      listen_address = var.listen_address
    },
    var.textfile_directory != "" ? { textfile_directory = var.textfile_directory } : {},
  )

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.node_exporter_secret_stage_script
    destination = "/tmp/node-exporter-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.node_exporter_secret_dir} bash /tmp/node-exporter-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.node_exporter_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.service_unit
    destination = "/tmp/node_exporter.service"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/node_exporter-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.node_exporter_secret_dir} bash /tmp/node-exporter-secret-stage.sh run -- bash /tmp/node_exporter-setup.sh < ${local.node_exporter_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/node_exporter-setup.sh /tmp/node-exporter-secret-stage.sh; exit $rc",
    ]
  }
}
