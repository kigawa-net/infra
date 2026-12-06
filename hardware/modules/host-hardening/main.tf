# 公開 IP を持つ VPS の、SSH と受信ファイアウォールを固める(kigawa-net/infra#337)。
#
# - sshd: パスワード認証と kbd-interactive を無効にし、root は鍵だけにする。
#   cloud-init の 50-cloud-init.conf が `PasswordAuthentication yes` を持つので、
#   sshd_config.d は先に読まれた値が勝つ(first-match)ことを使って、00- で上書きする。
# - ufw: 受信は既定で拒否。ssh は公開のまま(CI の GitHub-hosted runner は送信元を絞れない)、
#   WireGuard のハブからの UDP、wireguard_interface 上の指定 tcp ポートだけ許可する。
#   public_interface に指定したインターフェースからは tcp_ports_on_public_interface も許可する
#   (OpenBao の Web UI を外部のブラウザから開けるようにするため。cluster 用の 8201 は含めない)。
#
# ロックアウトを避けるため: sshd は `sshd -t` と有効な設定の確認に通ってから reload し、
# ufw は ssh を許可してから有効にする。失敗したら drop-in を戻す。
locals {
  sshd_dropin = <<-CONF
    # hardware/modules/host-hardening が置く。手で編集しない。
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    PermitRootLogin prohibit-password
    PubkeyAuthentication yes
    CONF

  ufw_rule_interfaces = concat([var.wireguard_interface], var.extra_interfaces)
  ufw_wg_rules = join("\n", flatten([
    for ifc in local.ufw_rule_interfaces : [
      for p in var.tcp_ports_on_wireguard :
      "ufw allow in on ${ifc} proto tcp to any port ${p} comment 'openbao ${p} (${ifc})'"
    ]
  ]))

  # 公開インターフェース(eth0 など)から入れるだけの許可。OpenBao の Web UI(8200)を
  # 外部のブラウザから開けるようにするため。cluster 用の 8201 はここに含めない
  # (cluster アドレスは overlay/wg のみでいい)。
  ufw_public_rules = var.public_interface == "" ? "" : join("\n", [
    for p in var.tcp_ports_on_public_interface :
    "ufw allow in on ${var.public_interface} proto tcp to any port ${p} comment 'openbao ${p} (${var.public_interface})'"
  ])

  # 上と同じコメントなのにインターフェースが限定されていないルール(手動で入れた古いもの)を
  # 消す。消さないと、宣言どおりの `on eth0` ルールと重複し、ノード側に Terraform で再現できない
  # 差分が残る。番号の大きい方から消す(消すと番号が詰まるため)。
  ufw_public_cleanup = var.public_interface == "" ? "" : <<-SCRIPT
      ufw status numbered | awk -F'[][]' -v ifc='${var.public_interface}' \
        '$0 ~ ("# openbao [0-9]+ \\(" ifc "\\)") && $0 !~ ("on " ifc) {n=$2; gsub(/ /,"",n); print n}' |
        sort -rn | while read -r n; do
          [ -n "$n" ] || continue
          ufw --force delete "$n" || true
        done
    SCRIPT

  # remote-exec の inline は dash で動いてしまうため、シバン付きのスクリプトを bash で明示的に実行する(journald-limit と同じ理由)。
  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

    dropin=/etc/ssh/sshd_config.d/00-hardening.conf
    had_dropin=0
    if [ -e "$dropin" ]; then had_dropin=1; cp -a "$dropin" /tmp/00-hardening.conf.bak; fi

    rollback_sshd() {
      if [ "$had_dropin" = 1 ]; then mv /tmp/00-hardening.conf.bak "$dropin"; else rm -f "$dropin"; fi
      echo "host-hardening: sshd の設定を戻しました" >&2
    }

    # 1. sshd。検証に通らなければ、reload せずに戻す
    install -d -m 0755 /etc/ssh/sshd_config.d
    install -m 0644 /tmp/00-hardening.conf "$dropin"
    rm -f /tmp/00-hardening.conf
    if ! sshd -t; then rollback_sshd; exit 1; fi
    effective=$(sshd -T)
    # sshd -T の表示は、Debian では `permitrootlogin without-password`(旧名のまま)、Ubuntu では `prohibit-password`。どちらも同じ意味
    for want in "passwordauthentication no" "kbdinteractiveauthentication no" "permitrootlogin (prohibit|without)-password" "pubkeyauthentication yes"; do
      if ! echo "$effective" | grep -Eqx "$want"; then
        echo "host-hardening: 有効な設定に '$want' が無い(ほかの drop-in が勝っている)" >&2
        rollback_sshd
        exit 1
      fi
    done
    systemctl reload ssh
    rm -f /tmp/00-hardening.conf.bak

    # 2. ufw。ssh を許可してから有効にする(ロックアウト防止)
    if ! command -v ufw >/dev/null; then
      DEBIAN_FRONTEND=noninteractive apt-get install -y ufw
    fi
    ufw default deny incoming
    ufw default allow outgoing
    ufw default deny routed
    ufw allow ${var.ssh_port}/tcp comment 'ssh'
    ufw allow from ${var.wireguard_hub_address} proto udp comment 'wireguard hub'
    ${local.ufw_wg_rules}
    ${local.ufw_public_cleanup}
    ${local.ufw_public_rules}
    ufw --force enable

    echo "host-hardening: 完了"
    ufw status verbose
    sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin) '
    SCRIPT
}

locals {
  hardening_secret_dir          = "/dev/shm/host-hardening-secrets"
  hardening_secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "host_hardening" {
  triggers = {
    host                   = var.host
    ssh_port               = var.ssh_port
    wireguard_interface    = var.wireguard_interface
    wireguard_hub_address  = var.wireguard_hub_address
    tcp_ports_on_wireguard = join(",", var.tcp_ports_on_wireguard)
    extra_interfaces       = join(",", var.extra_interfaces)
    public_interface       = var.public_interface
    tcp_ports_on_public    = join(",", var.tcp_ports_on_public_interface)
    sshd_dropin_hash       = sha256(local.sshd_dropin)
    setup_script_hash      = sha256(local.setup_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
  }

  provisioner "file" {
    content     = local.hardening_secret_stage_script
    destination = "/tmp/host-hardening-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.hardening_secret_dir} bash /tmp/host-hardening-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = var.sudo_password
    destination = "${local.hardening_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.sshd_dropin
    destination = "/tmp/00-hardening.conf"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/host-hardening-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.hardening_secret_dir} bash /tmp/host-hardening-secret-stage.sh run -- bash /tmp/host-hardening-setup.sh < ${local.hardening_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/host-hardening-setup.sh /tmp/host-hardening-secret-stage.sh; exit $rc",
    ]
  }
}
