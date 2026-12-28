data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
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
    ssh_key=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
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

locals {
  k8s_version_short   = regex("^\\d+\\.\\d+", var.k8s_version)
  secret_dir          = "/dev/shm/k8s-worker3-secrets"
  secret_stage_script = file("${path.module}/../../lib/secret-stage.sh")
}

resource "null_resource" "worker_node" {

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
      "SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = <<-SCRIPT
      #!/usr/bin/env bash
      set -euo pipefail
      exec > >(tee -a /tmp/k8s-setup.log) 2>&1

      cleanup() {
        if [ $? -ne 0 ]; then
          echo "=== Cleanup: rolling back changes ==="
          kubeadm reset -f 2>/dev/null || true
          apt-mark unhold kubelet kubeadm kubectl 2>/dev/null || true
          apt-get remove -y --purge kubelet kubeadm kubectl 2>/dev/null || true
          apt-get remove -y --purge containerd 2>/dev/null || true
          rm -f /etc/apt/sources.list.d/kubernetes.list
          rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
          rm -f /etc/modules-load.d/k8s.conf
          rm -f /etc/sysctl.d/k8s.conf
          apt-get autoremove -y 2>/dev/null || true
          echo "=== Cleanup complete ==="
        fi
      }
      trap cleanup EXIT

      swapoff -a
      sed -i '/^[^#].*[[:space:]]swap[[:space:]]/ s/^/#/' /etc/fstab

      modprobe br_netfilter || true
      modprobe overlay || true
      printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
      printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/k8s.conf
      sysctl --system

      apt-get update -y
      apt-get install -y containerd
      mkdir -p /etc/containerd
      containerd config default > /etc/containerd/config.toml
      sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
      systemctl enable --now containerd

      apt-get install -y apt-transport-https ca-certificates curl gpg
      mkdir -p /etc/apt/keyrings
      curl -fsSL https://pkgs.k8s.io/core:/stable:/v${local.k8s_version_short}/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
      echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${local.k8s_version_short}/deb/ /' > /etc/apt/sources.list.d/kubernetes.list
      apt-get update -y
      apt-get install -y kubelet kubeadm kubectl
      apt-mark hold kubelet kubeadm kubectl

      if [ ! -f /etc/kubernetes/kubelet.conf ]; then
        kubeadm join ${var.k8s_endpoint}:6443 \
          --token ${data.external.join_info.result.token} \
          --discovery-token-ca-cert-hash ${data.external.join_info.result.ca_cert_hash} \
          || { echo "kubeadm join failed with exit code: \$?"; exit 1; }
      fi

      # --- NVIDIA GPU support (GTX 650 / Kepler GK107) ---
      # nvidia-driver-470 is the last release supporting Kepler architecture.
      # Do NOT use ubuntu-drivers autoinstall: it installs 525+ which dropped Kepler support.
      apt-get install -y software-properties-common
      add-apt-repository -y ppa:graphics-drivers/ppa
      apt-get update -y
      apt-get install -y nvidia-driver-470

      # Install NVIDIA Container Toolkit
      curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
        | gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
      curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
        | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
        | tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
      apt-get update -y
      apt-get install -y nvidia-container-toolkit
      nvidia-ctk runtime configure --runtime=containerd
      systemctl restart containerd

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

      echo "=== k8s-worker3 setup complete. Reboot required to activate NVIDIA driver. ==="
      trap - EXIT
    SCRIPT
    destination = "/tmp/k8s-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-setup.sh < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }

  # token(kubeadm token createで毎回変わる)・ca_cert_hash・sudo_password・ssh_keyを
  # triggerに入れていたため、planのたびにworker_nodeが置き換え対象になり、さらに
  # 変更前のsudoパスワードがCIログに平文で出ていた(2026-10-03)。ノードのセットアップは
  # 初回のbootstrap用なので、host以外のtrigger変更では再作成しない。
  # 空のtoken/ca_cert_hashはjoin_infoのdata sourceで検証して止める。
  triggers = {
    host = var.host
  }

  lifecycle {
    ignore_changes = [triggers]
  }
}

resource "null_resource" "kubelet_image_gc" {
  triggers = {
    host           = var.host
    high_threshold = tostring(var.image_gc_high_threshold_percent)
    low_threshold  = tostring(var.image_gc_low_threshold_percent)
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
      "SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = <<-SCRIPT
      #!/usr/bin/env bash
      set -euo pipefail
      CONFIG=/var/lib/kubelet/config.yaml

      if grep -q '^imageGCHighThresholdPercent:' "$CONFIG"; then
        sed -i 's/^imageGCHighThresholdPercent:.*/imageGCHighThresholdPercent: ${var.image_gc_high_threshold_percent}/' "$CONFIG"
      else
        echo 'imageGCHighThresholdPercent: ${var.image_gc_high_threshold_percent}' >> "$CONFIG"
      fi

      if grep -q '^imageGCLowThresholdPercent:' "$CONFIG"; then
        sed -i 's/^imageGCLowThresholdPercent:.*/imageGCLowThresholdPercent: ${var.image_gc_low_threshold_percent}/' "$CONFIG"
      else
        echo 'imageGCLowThresholdPercent: ${var.image_gc_low_threshold_percent}' >> "$CONFIG"
      fi

      systemctl restart kubelet
    SCRIPT
    destination = "/tmp/kubelet-image-gc.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/kubelet-image-gc.sh < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/kubelet-image-gc.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# kubelet の maxPods 上限。既定110では pod 数が上限に達して
# Pending が常態化したため、2026-12-08 に手動で 150 へ引き上げ済み。
# 本リソースはその適用状態をコード化する (kubelet_image_gc と同型)。
# 変更時は kubelet が再起動する。実行中コンテナは維持されるが、
# 再起動中は新規スケジュールとステータス更新が止まる。
resource "null_resource" "kubelet_max_pods" {
  triggers = {
    host     = var.host
    max_pods = tostring(var.max_pods)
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
      "SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = <<-SCRIPT
      #!/usr/bin/env bash
      set -euo pipefail
      CONFIG=/var/lib/kubelet/config.yaml

      # 事前にバックアップを取り、YAML として検証してから再起動する
      cp -f "$CONFIG" "$CONFIG.bak.$(date +%F)"
      if grep -q '^maxPods:' "$CONFIG"; then
        sed -i 's/^maxPods:.*/maxPods: ${var.max_pods}/' "$CONFIG"
      else
        echo 'maxPods: ${var.max_pods}' >> "$CONFIG"
      fi
      python3 -c "import yaml; assert yaml.safe_load(open('$CONFIG'))['maxPods'] == ${var.max_pods}"

      systemctl restart kubelet
    SCRIPT
    destination = "/tmp/kubelet-max-pods.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/kubelet-max-pods.sh < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/kubelet-max-pods.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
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

# journald の上限(/run の ramdisk 圧迫対策、k8s-system#259)。
# k8s1/k8s2/k8s4/k8s-worker5 には適用済みだが、この3台には未適用だった。
# worker3 は 2026-10-05 時点で /run の tmpfs 6.3G に対し 6.2G 使用(98
# journald の上限(/run の ramdisk 圧迫対策、k8s-system#259)。
# k8s1/k8s2/k8s4/k8s-worker5 には適用済みだが、この3台には未適用だった。
# worker3 は 2026-10-05 時点で /run の tmpfs 6.3G に対し 6.2G 使用(98%)で
# DiskPressure が発生していた(infra#243 参照)。journald は既定で
# ファイルシステムの 10%(最大 4GB)まで log を ramdisk に書けるため、
# 小さな tmpfs を持つノードでは他の用途(sandbox/shm)を圧迫する。
module "journald_limit" {
  source = "../modules/journald-limit"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# in-tree NFS volumes (opencode-backend 等) に必要な mount.nfs を用意する。
# worker3 に nfs-common が無く FailedMount したため (worker4 には有り)。
# worker_node (triggers なし) とは別の resource にする。full 再プロビジョニング
# (kubelet/containerd の purge を含む) を避け、本パッケージだけを入れる。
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
      "SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.secret_dir}/sudo-pass"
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
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/nfs-client-setup.sh < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/nfs-client-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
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

# kubelet / containerd ログの件数 ("is reserved for" / "failed to delete task") を
# node_exporter の textfile collector 経由で出す (2026-12-28、worker5 と同じ監視を全 worker に広げる)。
module "node_exporter" {
  source = "../modules/node-exporter"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  # kubelet-log-metrics モジュールの textfile_directory(既定は同じ値)と合わせること。
  textfile_directory = "/var/lib/node_exporter/textfile"
}

module "kubelet_log_metrics" {
  source = "../modules/kubelet-log-metrics"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}
