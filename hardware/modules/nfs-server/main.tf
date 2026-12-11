# main 上の NFS サーバ(opencode-backend pod 用の state/dev 共有)。
# 切替運用の前提。SQLite 共有のため pod と main の opencode を同時起動しないこと
# (切替手順は kigawa-net-k8s の opencode/backend/README.md)。
locals {
  exports_block = join("\n", [
    for e in var.exports : "${e.path} ${e.clients}(${e.options})"
  ])
  exports_hash = sha256(join("\n", [
    for e in var.exports : "${e.path} ${e.clients}(${e.options})"
  ]))
  setup_script        = file("${path.module}/files/nfs-server-setup.sh")
  nfs_secret_dir      = "/dev/shm/nfs-server-secrets"
  secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "nfs_server" {
  triggers = {
    host          = var.host
    exports_hash  = local.exports_hash
    allow_cidr    = var.allow_cidr
    ensure_docker = tostring(var.ensure_docker_running)
    script_hash   = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.secret_stage_script
    destination = "/tmp/nfs-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.nfs_secret_dir} bash /tmp/nfs-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.nfs_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/nfs-server-setup.sh"
  }

  provisioner "file" {
    content     = "${local.exports_block}\n"
    destination = "/tmp/nfs-exports.block"
  }

  # set -x は使わない。sudo パスワードは標準入力のファイルで渡す(#441 と同じ)。
  # remote-exec の inline はシバンなしで転送され dash で動くため、
  # シバン付きスクリプトを `sudo bash` で明示的に実行する(node-exporter と同じ理由)。
  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.nfs_secret_dir} NFS_BLOCK_SRC=/tmp/nfs-exports.block NFS_ALLOW_CIDR=${var.allow_cidr} NFS_ENSURE_DOCKER=${var.ensure_docker_running ? "1" : "0"} bash /tmp/nfs-secret-stage.sh run -- bash /tmp/nfs-server-setup.sh < ${local.nfs_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/nfs-server-setup.sh /tmp/nfs-exports.block /tmp/nfs-secret-stage.sh; exit $rc",
    ]
  }
}
