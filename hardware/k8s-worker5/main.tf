data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.control_plane_ssh_key_bitwarden_id}") || exit 1
    # bwsが503等で空/nullを返すと、空の値のまま後続のSSH/sudoに進んでしまう
    # (2026-10-03のionos障害と同じ構造)。空ならエラーにしてplan/applyを止める。
    if [ -z "$value" ] || [ "$value" = "null" ]; then
      echo "ssh_key: bws secret is empty" >&2
      exit 1
    fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "sudo_password" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.sudo_password_bitwarden_id}") || exit 1
    # bwsが503等で空/nullを返すと、空の値のまま後続のSSH/sudoに進んでしまう
    # (2026-10-03のionos障害と同じ構造)。空ならエラーにしてplan/applyを止める。
    if [ -z "$value" ] || [ "$value" = "null" ]; then
      echo "sudo_password: bws secret is empty" >&2
      exit 1
    fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "join_info" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    ssh_key=$(bws_get_value "${var.control_plane_ssh_key_bitwarden_id}") || exit 1
    sudo_pass=$(bws_get_value "${var.sudo_password_bitwarden_id}") || exit 1
    if [ -z "$ssh_key" ] || [ "$ssh_key" = "null" ] || [ -z "$sudo_pass" ] || [ "$sudo_pass" = "null" ]; then
      echo "join_info: bws secret is empty" >&2
      exit 1
    fi

    tmpkey=$(mktemp)
    chmod 600 "$tmpkey"
    printf '%s\n' "$ssh_key" > "$tmpkey"

    cmd=$(ssh \
      -i "$tmpkey" \
      -o StrictHostKeyChecking=no \
      -o BatchMode=yes \
      "${var.control_plane_ssh_user}@${var.control_plane_host}" \
      "sudo -S -p \"\" kubeadm token create --print-join-command 2>/dev/null" <<<"$sudo_pass")

    rm -f "$tmpkey"

    token=$(printf '%s' "$cmd" | grep -oP '(?<=--token )\S+')
    hash=$(printf '%s' "$cmd"  | grep -oP '(?<=--discovery-token-ca-cert-hash )\S+')
    if [ -z "$token" ] || [ -z "$hash" ]; then
      echo "join_info: kubeadm token create did not return token/ca_cert_hash" >&2
      exit 1
    fi
    printf '{"token":"%s","ca_cert_hash":"%s"}' "$token" "$hash"
  EOT
  ]
}

resource "null_resource" "worker_node" {
  triggers = {
    host = var.host
    # Bump this value to re-run the provisioning script against an already-joined node.
    provision_script_version = "2"
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = data.external.ssh_key.result.value
  }

  # 秘密(sudo パスワード)は、tmpfs の一時置き場所へ file provisioner で送り、
  # sudo -S には標準入力のファイルで渡す(#441)。コマンド文字列にパスワードを入れない。
  provisioner "file" {
    content     = local.secret_stage_script
    destination = "/tmp/k8s-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.worker_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = <<-SCRIPT
      #!/bin/bash
      set -eo pipefail
      # set -x は使わない。kubeadm join の --token が /tmp/k8s-setup.log と
      # Terraform の出力に残るため。
      export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
      exec > >(tee -a /tmp/k8s-setup.log)
      exec 2>&1

      cleanup() {
        if [ $? -ne 0 ]; then
          echo "[cleanup] setup failed, rolling back..."
          kubeadm reset -f 2>/dev/null || true
          apt-mark unhold kubelet kubeadm kubectl 2>/dev/null || true
          apt-get remove -y --purge kubelet kubeadm kubectl 2>/dev/null || true
          apt-get remove -y --purge containerd 2>/dev/null || true
          rm -f /etc/apt/sources.list.d/kubernetes.list
          rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
          rm -f /etc/modules-load.d/k8s.conf
          rm -f /etc/sysctl.d/k8s.conf
          apt-get autoremove -y 2>/dev/null || true
          echo "[cleanup] rollback complete"
        fi
      }
      trap cleanup EXIT

      swapoff -a
      sed -i '/^[^#].*[[:space:]]swap[[:space:]]/ s/^/#/' /etc/fstab

      apt-get update -y
      apt-get install -y kmod

      printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
      modprobe overlay || true
      modprobe br_netfilter || true

      printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/k8s.conf
      sysctl --system

      apt-get install -y containerd
      mkdir -p /etc/containerd
      containerd config default > /etc/containerd/config.toml
      sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
      systemctl enable --now containerd

      apt-get install -y apt-transport-https ca-certificates curl gpg
      mkdir -p /etc/apt/keyrings
      curl -fsSL https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
      echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/ /' > /etc/apt/sources.list.d/kubernetes.list
      apt-get update -y
      apt-get install -y kubelet kubeadm kubectl
      apt-mark hold kubelet kubeadm kubectl

      if [ ! -f /etc/kubernetes/kubelet.conf ]; then
        kubeadm join ${var.k8s_endpoint}:6443 \
          --token ${data.external.join_info.result.token} \
          --discovery-token-ca-cert-hash ${data.external.join_info.result.ca_cert_hash} \
           || { echo "kubeadm join failed with exit code: $?"; exit 1; }
      fi

      # --- containerd image garbage collection ---
      # Unused image layers were filling the root disk and tripping kubelet's
      # disk-pressure eviction threshold. Prune daily via crictl.
      apt-get install -y cri-tools
      printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\n' > /etc/crictl.yaml

      cat > /etc/systemd/system/containerd-image-prune.service <<'UNIT'
[Unit]
Description=Prune unused containerd images

[Service]
Type=oneshot
ExecStart=/usr/bin/crictl rmi --prune
UNIT

      cat > /etc/systemd/system/containerd-image-prune.timer <<'UNIT'
[Unit]
Description=Daily containerd image prune

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
UNIT

      systemctl daemon-reload
      systemctl enable --now containerd-image-prune.timer
    SCRIPT
    destination = "/tmp/k8s-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# journald の上限(/ の枯渇対策、issue #254)。
module "journald_limit" {
  source = "../modules/journald-limit"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

module "node_exporter" {
  source = "../modules/node-exporter"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  # kubelet-log-metrics モジュールの textfile_dir(既定は同じ値)と合わせること (2026-12-28)。
  textfile_directory = "/var/lib/node_exporter/textfile"
}

# kubelet / containerd ログの "is reserved for" / "failed to delete task" の件数を textfile に書く。
# 2026-10-02 の worker5 障害の直接監視用 (2026-12-28)。
module "kubelet_log_metrics" {
  source = "../modules/kubelet-log-metrics"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

module "cluster_route" {
  source = "../modules/cluster-route"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
  # Core Router VIP(#241)1 本。k8s1 / k8s2 / k8s4 の keepalived(VRRP)が持つ VIP で、MASTER の 1 台に転送を任せる。
  # 以前は k8s1 / k8s2 / k8s4 の 3 台への ECMP だった。ECMP のハッシュ方式が既定(fib_multipath_hash_policy=0、
  # 宛先と送信元のアドレスのみ)のため、あるゲートウェイがダウンすると、そこに振られる通信(worker3 -> API の VIP
  # 10.0.0.100 など)が、常にそこへ流れ続け、`no route to host` になった(2026-10-05、k8s2 のダウン中に worker3 が
  # NotReady になった: issue #228)。VRRP の failover(約 1 秒)に任せることで、この固定を無くす。
  # 負荷分散はなくなる(MASTER の 1 台に集まる)。
  gateways = [var.core_router_vip]

  # Karmada(Soichiro の VM)への経路。Inuyama の BGP(k8s4)が学習する 10.255.10.12/32 を含む範囲を、
  # クラスタLANと同じ next-hop(k8s1/k8s2/k8s4)に向ける。
  # 172.31.254.2/32: IONOS の Karmada etcd #3(WireGuard のアドレス)。Inuyama の etcd #1 が、メンバー間の通信に使う。
  # 172.31.254.2/32 だけだったのを /24 に広げる。WG 側の各ピア(ionos / runner / bao 等)から worker へ来た
  # 通信の戻り経路で、これが無いと戻りがデフォルトGW(192.168.1.1)へ出て非対称になり破棄される(2026-11-05 調査)。
  extra_destination_cidrs = ["10.255.10.0/24", "172.31.254.0/24", "10.250.0.0/24"]
}

# 内部ドメイン(kigawa.net など)を、kresd に向ける。ノードは、自宅ルーターで k8s.kigawa.net を引いており、
# ルーターの上流(k8s2)が止まると、kubelet が API に繋がらなくなった(2026-10-04)。
module "node_dns" {
  source = "../modules/node-dns"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# MAAS の /off(kigawa-net/infra#416)から、SSH で shutdown を受ける専用ユーザー(maas-shutdown)の受け口。
# join(null_resource.worker_node)とは別の resource にする(join は、triggers が変わらない限り再実行されず、この設定が届かないため)。
# 公開鍵が空のときも、この resource は残す。公開鍵を空に戻したとき、ユーザーと sudoers を消すため(files/maas-shutdown-setup.sh)。
# 秘密(sudo パスワード)は、tmpfs(/dev/shm)の一時置き場所へ file provisioner で送り、sudo -S には標準入力のファイルで渡す(#417 のレビュー対応)。
# 共通ヘルパー lib/secret-stage.sh が、前回の残骸を消し(prepare)、終了時に必ず消す(run)。コマンド文字列に、パスワードは入れない。
locals {
  worker_secret_dir        = "/dev/shm/k8s-worker-secrets"
  maas_shutdown_secret_dir = "/dev/shm/maas-shutdown-secrets"
  secret_stage_script      = file("${path.module}/../../lib/secret-stage.sh")
}

resource "null_resource" "maas_shutdown" {
  triggers = {
    host         = var.host
    public_key   = var.maas_shutdown_public_key
    allowed_from = join(",", var.maas_shutdown_allowed_from)
    script_hash  = filesha256("${path.module}/files/maas-shutdown-setup.sh")
    stage_hash   = sha256(local.secret_stage_script)
  }

  lifecycle {
    precondition {
      condition     = var.maas_shutdown_public_key == "" || length(var.maas_shutdown_allowed_from) > 0
      error_message = "k8s-worker5: maas_shutdown_public_key を指定するときは、maas_shutdown_allowed_from(Rack の IP)も必須です(from の無い鍵は作らない)。"
    }
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = data.external.ssh_key.result.value
  }

  # 前回の残骸を消し、0600 の空のファイルを作る(最初に行う)
  provisioner "file" {
    content     = local.secret_stage_script
    destination = "/tmp/maas-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.maas_shutdown_secret_dir} bash /tmp/maas-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.maas_shutdown_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    source      = "${path.module}/files/maas-shutdown-setup.sh"
    destination = "/tmp/maas-shutdown-setup.sh"
  }

  # sudo のパスワードは、標準入力のファイルで渡す。run は、終了コードを保って、置き場所を必ず消す。
  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.maas_shutdown_secret_dir} bash /tmp/maas-secret-stage.sh run -- env MAAS_SHUTDOWN_PUBLIC_KEY='${var.maas_shutdown_public_key}' MAAS_SHUTDOWN_ALLOWED_FROM='${join(",", var.maas_shutdown_allowed_from)}' bash /tmp/maas-shutdown-setup.sh < ${local.maas_shutdown_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/maas-shutdown-setup.sh /tmp/maas-secret-stage.sh; exit $rc",
    ]
  }
}

# NVIDIA GPU(RTX 3060)のドライバと Container Toolkit(#302)。
# 既定は無効。drain → enabled=true で apply → 再起動 → uncordon の手順は modules/nvidia-gpu-node/README.md。
module "nvidia_gpu_node" {
  source = "../modules/nvidia-gpu-node"

  enabled         = var.nvidia_gpu_enabled
  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
  driver_package  = var.nvidia_driver_package
}

# in-tree NFS volumes (opencode-backend 等) に必要な mount.nfs を用意する。
# worker3 に nfs-common が無く FailedMount したため (worker4 には有り)。
# worker_node の再作成 (kubelet/containerd の purge を含む) を避け、
# 本パッケージだけを入れる専用 resource。
resource "null_resource" "nfs_client" {
  triggers = {
    host = var.host
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = data.external.ssh_key.result.value
  }

  provisioner "file" {
    content     = local.secret_stage_script
    destination = "/tmp/k8s-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.worker_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = <<-SCRIPT
      #!/usr/bin/env bash
      set -euo pipefail
      if [ -x /sbin/mount.nfs ] || [ -x /usr/sbin/mount.nfs ]; then
        echo "nfs-common already present"
        exit 0
      fi
      apt-get update -y
      DEBIAN_FRONTEND=noninteractive apt-get install -y nfs-common
    SCRIPT
    destination = "/tmp/nfs-client-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/nfs-client-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/nfs-client-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# ハードハング時の自動復旧(softdog + systemd watchdog、kigawa-net/infra#669)。
# 2026-12-09 worker3 が応答不能になり 1 時間以上 NotReady だった。
# systemd が 30 秒 pet できなければ自動再起動する。設定は次回起動時から有効。
module "node_watchdog" {
  source = "../modules/node-watchdog"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# unattended-upgrades → needrestart が containerd.service を再起動するのを防ぐ(2026-12-19)。
# needrestart はコンテナ内プロセスを containerd.service に帰属させてしまい、自動更新のたびに
# CRI を約13秒不通にする(worker4 は 12-16/17/19、k8s4 は 12-18 06:49:58 に再起動し、
# 後者は Node Ready フラップ 06:50:06 と一致)。本当に必要な再起動はメンテナンス時に手動で行う。
module "needrestart_exclude" {
  source = "../modules/needrestart-exclude"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
  units           = ["containerd.service"]
}
