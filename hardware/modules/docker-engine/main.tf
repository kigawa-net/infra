# main 上の Docker Engine (イメージビルド用)。docker-ce は削除済み(rc)のため、
# Ubuntu リポジトリの docker.io を入れる。/ は空き 319G あり問題なし。
resource "null_resource" "docker_engine" {
  triggers = {
    host         = var.host
    packages     = join(" ", var.packages)
    script_hash  = sha256(file("${path.module}/files/docker-engine-setup.sh"))
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = file("${path.module}/../../../lib/secret-stage.sh")
    destination = "/tmp/docker-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=/dev/shm/docker-engine-secrets bash /tmp/docker-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "/dev/shm/docker-engine-secrets/sudo-pass"
  }

  provisioner "file" {
    content     = file("${path.module}/files/docker-engine-setup.sh")
    destination = "/tmp/docker-engine-setup.sh"
  }

  # set -x は使わない。sudo パスワードは標準入力のファイルで渡す。
  # remote-exec の inline はシバンなしで転送され dash で動くため、
  # シバン付きスクリプトを `sudo bash` で明示的に実行する。
  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=/dev/shm/docker-engine-secrets DOCKER_PACKAGES=${join(" ", var.packages)} bash /tmp/docker-secret-stage.sh run -- bash /tmp/docker-engine-setup.sh < /dev/shm/docker-engine-secrets/sudo-pass; rc=$?; rm -f /tmp/docker-engine-setup.sh /tmp/docker-secret-stage.sh; exit $rc",
    ]
  }
}
