# k8s-main(192.168.1.242)。自宅の開発ホスト(main)をprodクラスタのworkerにする。
# 変更前は単独のcontrol-plane(v1.34)だったため、初回は kubeadm reset で既存クラスタを
# 捨ててから join する(ローカルのworkloadは消える。所有者の了承済み)。
# 以後は通常のworkerとして管理する。GPU(Arc A750 + GTX 1050)のIaC管理は対象外。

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
    sudo_pass=$(bws_get_value "${var.control_plane_sudo_password_bitwarden_id}") || exit 1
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

# 秘密(sudo パスワード)は、tmpfs(/dev/shm)の一時置き場所へ file provisioner で送り、
# sudo -S には標準入力のファイルで渡す(#417 のレビュー対応)。
# 共通ヘルパー lib/secret-stage.sh が、前回の残骸を消し(prepare)、終了時に必ず消す(run)。
# コマンド文字列に、パスワードは入れない。
locals {
  secret_stage_script = file("${path.module}/../../lib/secret-stage.sh")
  worker_secret_dir   = "/dev/shm/k8s-main-secrets"
}

resource "null_resource" "worker_node" {
  triggers = {
    host = var.host
    # Bump this value to re-run the provisioning script against an already-joined node.
    provision_script_version = "1"
  }

  # 10.0.0.100(API VIP)への経路が無いと join が失敗する。main は従来オーバーレイに
  # 居なかったため、先に cluster-route を適用して Core Router VIP 経由にする。
  depends_on = [module.cluster_route]

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = data.external.ssh_key.result.value
  }

  # 前回の残骸を消し、0600 の空のファイルを作る(最初に行う)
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

      # --- migration from standalone control-plane ---
      # main は以前単独の control-plane(v1.34)だった。kubelet.conf が prod の
      # API(10.0.0.100 / k8s.kigawa.net)を向いていなければ、既存クラスタを捨てる。
      # ローカルの workload は消える(所有者の了承済み)。既存の kubeadm(1.34)で
      # reset してから、後段で 1.30 にダウングレードする。
      if [ -f /etc/kubernetes/kubelet.conf ]; then
        if ! grep -qE '10\.0\.0\.100|k8s\.kigawa\.net' /etc/kubernetes/kubelet.conf 2>/dev/null; then
          echo "[migrate] existing non-prod cluster detected, resetting..."
          kubeadm reset -f || true
          rm -f /etc/kubernetes/kubelet.conf
        fi
      fi

      swapoff -a
      sed -i '/^[^#].*[[:space:]]swap[[:space:]]/ s/^/#/' /etc/fstab

      # --- disable dead third-party repos (main は開発用ワークステーション) ---
      # Unity Hub と nvidia-container-toolkit の apt リポジトリは Release ファイルが無く、
      # apt-get update 全体を失敗させる(Ubuntu 26.04)。k8s 用パッケージの導入に必要なので無効化する。
      # (必要になればファイルのコメントを外して戻せる。yarn は既に Enabled: no)
      if [ -f /etc/apt/sources.list.d/unityhub.list ]; then
        sed -i 's/^\s*deb /# deb /' /etc/apt/sources.list.d/unityhub.list || true
      fi
      if [ -f /etc/apt/sources.list.d/nvidia-container-toolkit.list ]; then
        sed -i 's/^\s*deb /# deb /' /etc/apt/sources.list.d/nvidia-container-toolkit.list || true
      fi

      apt-get update -y
      apt-get install -y kmod

      printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
      modprobe overlay || true
      modprobe br_netfilter || true

      printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/k8s.conf
      sysctl --system

      apt-get install -y containerd
      mkdir -p /etc/containerd
      # main には nvidia-container-toolkit の残骸(/etc/containerd/conf.d/99-nvidia.toml)があり、
      # containerd のバージョンと合わず起動を妨げる(containerd: ... got `4`)。worker 化では
      # GPU を使わない(GPU の IaC 管理は対象外)ため退避する。必要になれば戻せる。
      if [ -f /etc/containerd/conf.d/99-nvidia.toml ]; then
        echo "[k8s-main] moving aside stale nvidia containerd drop-in"
        mv /etc/containerd/conf.d/99-nvidia.toml /etc/containerd/conf.d/99-nvidia.toml.disabled-by-k8s-main || true
      fi
      containerd config default > /etc/containerd/config.toml
      sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
      systemctl enable --now containerd

      apt-get install -y apt-transport-https ca-certificates curl gpg
      mkdir -p /etc/apt/keyrings
      curl -fsSL https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
      echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/ /' > /etc/apt/sources.list.d/kubernetes.list
      apt-get update -y
      # main は 1.34 が入っているため --allow-downgrades が要る(新規構築では無害)。
      apt-get install -y --allow-downgrades kubelet kubeadm kubectl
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

  # sudo のパスワードは、標準入力のファイルで渡す。run は、終了コードを保って、置き場所を必ず消す。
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
}

module "cluster_route" {
  source = "../modules/cluster-route"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
  # Core Router VIP(#241)1 本。k8s1 / k8s2 / k8s4 の keepalived(VRRP)が持つ VIP で、MASTER の 1 台に転送を任せる。
  gateways = [var.core_router_vip]

  # Karmada(Soichiro の VM)への経路。Inuyama の BGP(k8s4)が学習する 10.255.10.12/32 を含む範囲を、
  # クラスタLANと同じ next-hop(k8s1/k8s2/k8s4)に向ける。
  # EasyTier のオーバーレイ(10.250.0.0/24)と WireGuard のオーバーレイ(172.31.254.0/24)は、
  # WG 側の各ピアからの戻り経路(非対称防止、2026-11-05 調査)。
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
  # 2026-12-12: 実機に 10-internal-dns.conf が無く、kube-proxy が k8s.kigawa.net を公開IPに解決していたため再適用
  revision = "2"
}

# in-tree NFS volumes (opencode-backend 等) に必要な mount.nfs を用意する。
# worker3 に nfs-common が無く FailedMount したため (worker4 には有り)。
# worker_node の再作成 (kubelet/containerd の purge を含む) を避け、
# 本パッケージだけを入れる専用 resource。
resource "null_resource" "nfs_client" {
  triggers = {
    host = var.host
    # Bump this value to re-run against an already-provisioned node.
    provision_script_version = "1"
  }

  depends_on = [module.cluster_route]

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

# canal の DaemonSet は nodeSelector に canal-cni=enabled を持つ。このラベルが無いノードには
# CNI の Pod が入らず、Pod のネットワークが成立しない(2026-12-11 に main で、nfd・virt-handler などが
# CrashLoopBackOff になった)。join しただけでは付かないので、ここで付ける。
# worker_node の再作成(kubelet/containerd の purge)を避けるため、専用の resource にする。
# 秘密はコマンド文字列に入れない(join_info と同じく、sudo パスワードは here-string の標準入力で渡す)。
resource "null_resource" "canal_label" {
  triggers = {
    node_name          = var.node_name
    control_plane_host = var.control_plane_host
    # 既に join 済みのノードで再実行したいときは、この値を上げる。
    label_script_version = "1"
  }

  depends_on = [null_resource.worker_node]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      source "${path.module}/../../lib/bws-retry.sh"
      ssh_key=$(bws_get_value "${var.control_plane_ssh_key_bitwarden_id}") || exit 1
      sudo_pass=$(bws_get_value "${var.control_plane_sudo_password_bitwarden_id}") || exit 1
      if [ -z "$ssh_key" ] || [ "$ssh_key" = "null" ] || [ -z "$sudo_pass" ] || [ "$sudo_pass" = "null" ]; then
        echo "canal_label: bws secret is empty" >&2
        exit 1
      fi

      tmpkey=$(mktemp)
      trap 'rm -f "$tmpkey"' EXIT
      chmod 600 "$tmpkey"
      printf '%s\n' "$ssh_key" > "$tmpkey"

      ssh \
        -i "$tmpkey" \
        -o StrictHostKeyChecking=no \
        -o BatchMode=yes \
        "${var.control_plane_ssh_user}@${var.control_plane_host}" \
        "sudo -S -p \"\" kubectl --kubeconfig /etc/kubernetes/admin.conf label node ${var.node_name} canal-cni=enabled --overwrite" <<<"$sudo_pass"
    EOT
  }
}

# gpu-operator の operands(driver・toolkit・device-plugin などの DaemonSet)を、main に載せない。
# nvidia.com/gpu.deploy.operands=false が付いたノードには、operands の Pod が入らない。手動で付けていたものを IaC に取り込む。
# canal_label と同じく、worker_node の再作成を避けるため、専用の resource にする。--overwrite なので冪等。
resource "null_resource" "gpu_operands_label" {
  triggers = {
    node_name          = var.node_name
    control_plane_host = var.control_plane_host
    # 既に適用済みのノードで再実行したいときは、この値を上げる。
    label_script_version = "1"
  }

  depends_on = [null_resource.worker_node]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      source "${path.module}/../../lib/bws-retry.sh"
      ssh_key=$(bws_get_value "${var.control_plane_ssh_key_bitwarden_id}") || exit 1
      sudo_pass=$(bws_get_value "${var.control_plane_sudo_password_bitwarden_id}") || exit 1
      if [ -z "$ssh_key" ] || [ "$ssh_key" = "null" ] || [ -z "$sudo_pass" ] || [ "$sudo_pass" = "null" ]; then
        echo "gpu_operands_label: bws secret is empty" >&2
        exit 1
      fi

      tmpkey=$(mktemp)
      trap 'rm -f "$tmpkey"' EXIT
      chmod 600 "$tmpkey"
      printf '%s\n' "$ssh_key" > "$tmpkey"

      ssh \
        -i "$tmpkey" \
        -o StrictHostKeyChecking=no \
        -o BatchMode=yes \
        "${var.control_plane_ssh_user}@${var.control_plane_host}" \
        "sudo -S -p \"\" kubectl --kubeconfig /etc/kubernetes/admin.conf label node ${var.node_name} nvidia.com/gpu.deploy.operands=false --overwrite" <<<"$sudo_pass"
    EOT
  }
}

# main は開発 PC でもあり、ufw が有効(既定: incoming deny / routed deny)。k8s の worker として必要な通信を許可する。
# 許可が無いと、(1) API サーバーから kubelet(10250)に届かず kubectl logs/exec が失敗し、
# (2) 他ノードからの VXLAN(8472/udp)が届かず、(3) cni0 の Pod の通信が転送の既定 deny で落ちる。
# 2026-12-11 に、main 上の DaemonSet の Pod が CrashLoopBackOff になった原因。
# ufw が無効・未導入なら何もしない。ルールの追加は冪等(既にあれば、ufw が "Skipping adding existing rule" と返す)。
# canal(Calico の policy + flannel)の Pod は、cni0 ではなく、Pod ごとの veth(cali*)から入る。Pod → Service VIP(IPVS は INPUT を通る)と
# Pod → 外への転送は、cali+ を許可しないと ufw に落とされる(2026-12-14。DNS が引けず、Forgejo が DB に繋がらなかった)。
# 一度足したルールは、この resource を消しても自動では消えない(ufw delete が要る)。
resource "null_resource" "k8s_firewall" {
  triggers = {
    host      = var.host
    node_cidr = var.node_cidr
    # 既に適用済みのノードで再実行したいときは、この値を上げる。
    firewall_script_version = "3"
  }

  # 同じ tmpfs の置き場所(local.worker_secret_dir)を使う resource と、同時に走らせない。
  depends_on = [null_resource.worker_node, null_resource.nfs_client]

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
      NODE_CIDR='${var.node_cidr}'
      if ! command -v ufw >/dev/null 2>&1 || ! ufw status 2>/dev/null | grep -q "^Status: active"; then
        echo "ufw is inactive or missing, skipping firewall rules"
        exit 0
      fi
      ufw allow from "$NODE_CIDR" to any port 10250 proto tcp comment 'kubelet (kigawa-iac)'
      ufw allow from "$NODE_CIDR" to any port 8472 proto udp comment 'flannel vxlan (kigawa-iac)'
      # hostNetwork の exporter。Pod からノード IP へ出ると NAT されて送信元が
      # ノード IP になるため、-i flannel.1 の許可では通らない。10250/8472 と同じく
      # NODE_CIDR からのみ開ける。無いと Prometheus の 3 ターゲットが恒久的に
      # InstanceDown になる(2026-12-14: kube-proxy 10249 / conntrack-exporter 9500 /
      # metallb speaker 7472)。
      ufw allow from "$NODE_CIDR" to any port 10249 proto tcp comment 'kube-proxy metrics (kigawa-iac)'
      ufw allow from "$NODE_CIDR" to any port 9500 proto tcp comment 'conntrack-exporter metrics (kigawa-iac)'
      ufw allow from "$NODE_CIDR" to any port 7472 proto tcp comment 'metallb speaker metrics (kigawa-iac)'
      for dev in cni0 flannel.1 "cali+"; do
        ufw allow in on "$dev" comment "k8s pod network $dev (kigawa-iac)"
        ufw route allow in on "$dev" comment "k8s pod network $dev (kigawa-iac)"
        ufw route allow out on "$dev" comment "k8s pod network $dev (kigawa-iac)"
      done
    SCRIPT
    destination = "/tmp/k8s-firewall-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-firewall-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-firewall-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# main の /etc/hosts に、API の名前を VIP で固定する。
# main は有線(内部 DNS)と無線(別ルーターの DNS)の両方を持ち、無線側の DNS は k8s.kigawa.net を
# 公開 IP(74.208.55.86、6443 は届かない)に解決する。kube-proxy は hostNetwork の Pod で、kubelet が渡す
# resolv.conf の上流サーバーを直接引くため、systemd-resolved のルーティングドメインでは防げず、
# API に届かず Service の同期が止まった(2026-12-11。Service IP 経由の DNS が約半数失敗し、DaemonSet が CrashLoop)。
# hostNetwork の Pod は、ノードの /etc/hosts を共有する。VIP は kube-vip で固定。
# マーカー(kigawa-iac)の行だけを書き換える。冪等。
resource "null_resource" "api_hosts" {
  triggers = {
    host         = var.host
    api_vip      = var.k8s_api_vip
    api_hostname = var.k8s_api_hostname
    # 既に適用済みのノードで再実行したいときは、この値を上げる。
    hosts_script_version = "1"
  }

  # 同じ tmpfs の置き場所(local.worker_secret_dir)を使う resource と、同時に走らせない。
  depends_on = [null_resource.worker_node, null_resource.nfs_client, null_resource.k8s_firewall]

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
      VIP='${var.k8s_api_vip}'
      NAME='${var.k8s_api_hostname}'
      MARK='# kigawa-iac'
      line="$VIP $NAME $MARK"
      # マーカー付きの行だけを置き換える(他の行には触れない)。既に同じ行なら何もしない。
      if grep -qxF "$line" /etc/hosts; then
        echo "hosts entry already present"
        exit 0
      fi
      tmp=$(mktemp)
      grep -vE "[[:space:]]$NAME[[:space:]]+$MARK\$" /etc/hosts > "$tmp" || true
      printf '%s\n' "$line" >> "$tmp"
      cat "$tmp" > /etc/hosts
      rm -f "$tmp"
    SCRIPT
    destination = "/tmp/k8s-api-hosts-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-api-hosts-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-api-hosts-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# 有線の NetworkManager 接続に、ルーティングドメイン(~kigawa.net・~onemc.world)を持たせる。
# main は有線と無線(別ルーター)の DNS を両方持つ。内部ドメインを、有線側の DNS に向けるための設定。
# プロファイルの書き換えだけで、接続の再適用(nmcli device reapply)はしない。再適用はリンクの設定を変えるので、
# 反映が要るときは、手で確認しながら行う(次に接続が上がったときにも反映される)。冪等(同じ値なら何もしない)。
resource "null_resource" "nm_dns_search" {
  triggers = {
    host       = var.host
    nic        = var.node_nic
    dns_search = join(",", var.node_dns_search)
    # 既に適用済みのノードで再実行したいときは、この値を上げる。
    nm_script_version = "1"
  }

  # 同じ tmpfs の置き場所(local.worker_secret_dir)を使う resource と、同時に走らせない。
  depends_on = [null_resource.worker_node, null_resource.nfs_client, null_resource.k8s_firewall, null_resource.api_hosts]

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
      NIC='${var.node_nic}'
      WANT='${join(",", [for d in var.node_dns_search : "~${d}"])}'
      if ! command -v nmcli >/dev/null 2>&1; then
        echo "nmcli is missing, skipping"
        exit 0
      fi
      con=$(nmcli -g GENERAL.CONNECTION device show "$NIC" 2>/dev/null || true)
      if [ -z "$con" ]; then
        echo "no active NetworkManager connection on $NIC, skipping"
        exit 0
      fi
      have=$(nmcli -g ipv4.dns-search connection show "$con")
      if [ "$have" = "$WANT" ]; then
        echo "dns-search already set on '$con'"
        exit 0
      fi
      nmcli connection modify "$con" ipv4.dns-search "$WANT"
      echo "dns-search on '$con': '$have' -> '$WANT'(再適用はしていない)"
    SCRIPT
    destination = "/tmp/k8s-nm-dns-search-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-nm-dns-search-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-nm-dns-search-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

# 古い flannel の CNI 設定(/etc/cni/net.d/10-flannel.conflist)を消す。
# canal へ移行したあとも残っていて、canal の設定(10-canal.conflist)が使えない間に作られた Pod が
# flannel(cni0、IPAM の保存先 cbr0)側で IP を取り、canal(cali*、保存先 k8s-pod-network)側の Pod と
# 同じ IP になった(2026-12-14。172.16.5.9 が mcp-growi と virt-handler で重複し、virt-handler が
# API に届かず 487 回再起動した)。canal の設定がある場合だけ消す。冪等。
# 既存の Pod には触らない。cni0 側の Pod は、削除して作り直すと canal 側で作られる。
resource "null_resource" "stale_flannel_cni_conf" {
  triggers = {
    host = var.host
    # 既に適用済みのノードで再実行したいときは、この値を上げる。
    cni_conf_script_version = "1"
  }

  # 同じ tmpfs の置き場所(local.worker_secret_dir)を使う resource と、同時に走らせない。
  depends_on = [null_resource.worker_node, null_resource.nfs_client, null_resource.k8s_firewall, null_resource.api_hosts, null_resource.nm_dns_search]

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
      DIR=/etc/cni/net.d
      if [ ! -f "$DIR/10-canal.conflist" ]; then
        echo "canal の CNI 設定が無いので、flannel の設定は消さない" >&2
        exit 0
      fi
      if [ ! -e "$DIR/10-flannel.conflist" ]; then
        echo "flannel の CNI 設定は既に無い"
        exit 0
      fi
      rm -f "$DIR/10-flannel.conflist"
      echo "flannel の CNI 設定を削除した"
    SCRIPT
    destination = "/tmp/k8s-cni-conf-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.worker_secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash /tmp/k8s-cni-conf-setup.sh < ${local.worker_secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-cni-conf-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}
