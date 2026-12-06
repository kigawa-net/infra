locals {
  control_plane_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=a
    exec > >(tee -a /tmp/k8s-control-plane-setup.log) 2>&1

    _kubeadm_ran=0

    # 2026-09-23のインシデント: 既にkubeadm join/init済みのノード(admin.confが
    # 既存)に対してこのスクリプトを再実行した際、途中のapt-get等が失敗すると
    # cleanup()が発動し、まだ新規joinを一度もしていないのに(_kubeadm_ran=0の
    # ままでも)kubelet/kubeadm/kubectl/containerdをpurgeしてしまい、正常に
    # 稼働していたcontrol-planeノードのkubeletが消えてNotReadyになった
    # (k8s4・k8s2の両方で発生)。スクリプト開始時点で既にadmin.confが存在した
    # かどうかを記録し、「既存ノードの再調整」の場合はcleanup()でのpurgeを
    # スキップする(真にゼロから新規joinを試みて失敗した場合のみロールバック
    # する、という本来の意図に限定する)。
    _preexisting_node=0
    if [ -f /etc/kubernetes/admin.conf ]; then
      _preexisting_node=1
    fi

    cleanup() {
      if [ $? -ne 0 ]; then
        echo "[cleanup] setup failed"
        if [ "$_preexisting_node" = "1" ]; then
          echo "[cleanup] this node was already joined before this run; skipping package purge/kubeadm reset to avoid taking down a working control-plane node"
          if [ "$_kubeadm_ran" = "1" ]; then
            kubeadm reset -f 2>/dev/null || true
            rm -f /home/${var.ssh_user}/.kube/config
          fi
          return
        fi
        echo "[cleanup] fresh install failed, rolling back..."
        if [ "$_kubeadm_ran" = "1" ]; then
          kubeadm reset -f 2>/dev/null || true
          rm -f /home/${var.ssh_user}/.kube/config
        fi
        apt-mark unhold kubelet kubeadm kubectl 2>/dev/null || true
        DEBIAN_FRONTEND=noninteractive apt-get remove -y --purge kubelet kubeadm kubectl 2>/dev/null || true
        DEBIAN_FRONTEND=noninteractive apt-get remove -y --purge containerd 2>/dev/null || true
        rm -f /etc/apt/sources.list.d/kubernetes.list
        rm -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg
        rm -f /etc/modules-load.d/k8s.conf
        rm -f /etc/sysctl.d/k8s.conf
        DEBIAN_FRONTEND=noninteractive apt-get autoremove -y 2>/dev/null || true
        echo "[cleanup] rollback complete"
      fi
    }
    trap cleanup EXIT

    # 同一ホスト上の他モジュール(wireguard/keepalived/knot等)のapt-getとの
    # 並列実行やOSのunattended-upgradesとの競合でdpkgロックが取れず失敗することが
    # ある。事前にロックが空くのを待つだけではチェック直後に別プロセスが
    # 取ってしまうTOCTOU競合があるため、実際に失敗した場合はリトライする
    # (hardware/modules/wireguardと同じ対応)。
    wait_for_dpkg_lock() {
      for i in $(seq 1 60); do
        if ! fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock >/dev/null 2>&1; then
          return 0
        fi
        echo "dpkg lock is held by another process, waiting... ($i/60)"
        sleep 5
      done
      echo "timed out waiting for dpkg lock" >&2
      return 1
    }

    apt_get_retry() {
      for attempt in $(seq 1 20); do
        wait_for_dpkg_lock
        if "$@"; then
          return 0
        fi
        echo "apt-get command failed (attempt $attempt/20), retrying in 5s..." >&2
        sleep 5
      done
      echo "apt-get command failed after 20 attempts" >&2
      return 1
    }

    apt_get_retry apt-get update -y
    apt_get_retry apt-get install -y kmod

    printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
    modprobe overlay || true
    modprobe br_netfilter || true

    printf 'net.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nnet.ipv4.ip_forward = 1\n' > /etc/sysctl.d/k8s.conf
    sysctl --system

    apt_get_retry apt-get install -y containerd
    mkdir -p /etc/containerd
    containerd config default > /etc/containerd/config.toml
    sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
    systemctl enable --now containerd

    apt_get_retry apt-get install -y apt-transport-https ca-certificates curl gpg
    mkdir -p /etc/apt/keyrings
    curl -fsSL https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v${var.k8s_version}/deb/ /' > /etc/apt/sources.list.d/kubernetes.list
    apt_get_retry apt-get update -y
    apt_get_retry apt-get install -y kubelet kubeadm kubectl
    apt-mark hold kubelet kubeadm kubectl
    systemctl enable --now kubelet

    if [ ! -f /etc/kubernetes/admin.conf ]; then
      _kubeadm_ran=1
      # join 用の値はスクリプトに埋め込まない。埋め込むと plan のたびに kubeadm token
      # が再発行されて script のハッシュが変わり、control_plane が毎回置換される
      # (kubeadm の再実行。稼働中ノードでは join をスキップするが apt 等は再実行される)。
      # 代わりに実行時の環境変数 JOIN_TOKEN / JOIN_CA_CERT_HASH / JOIN_CERTIFICATE_KEY
      # で渡す(triggers のハッシュ対象外)。値は kubeadm token の既定 TTL(24h)の
      # 使い捨てで、スクリプトファイルにも残らない。
      if [ -n "$${JOIN_TOKEN:-}" ]; then
        kubeadm join ${var.k8s_endpoint}:6443 \
          --token "$JOIN_TOKEN" \
          --discovery-token-ca-cert-hash "$JOIN_CA_CERT_HASH" \
          --control-plane \
          --certificate-key "$JOIN_CERTIFICATE_KEY"
      else
        kubeadm init \
          --control-plane-endpoint ${var.k8s_endpoint}:6443 \
          --upload-certs \
          --pod-network-cidr ${var.pod_network_cidr}
        kubectl --kubeconfig=/etc/kubernetes/admin.conf apply -f ${var.cni_manifest_url}
      fi
    fi

    mkdir -p /home/${var.ssh_user}/.kube
    cp /etc/kubernetes/admin.conf /home/${var.ssh_user}/.kube/config
    chown ${var.ssh_user}:${var.ssh_user} /home/${var.ssh_user}/.kube/config

    # kubeadmはデフォルトでkube-scheduler/kube-controller-manager/etcdのメトリクス
    # ポートを127.0.0.1にのみbindする。Prometheus(Pod network側)からスクレイプ
    # できずKubeSchedulerDown等の恒常的な誤検知アラートになるため、メトリクス専用
    # ポート(10259/10257/2381、いずれもapiserver/etcdクライアントポートとは別)を
    # 0.0.0.0へ変更する。既存クラスタへの再適用でも安全なようif文の外で無条件・
    # 冪等に実行する(kubeletがstatic pod manifestの変更を検知して自動再起動する)。
    sed -i 's/--bind-address=127.0.0.1/--bind-address=0.0.0.0/' /etc/kubernetes/manifests/kube-scheduler.yaml
    sed -i 's/--bind-address=127.0.0.1/--bind-address=0.0.0.0/' /etc/kubernetes/manifests/kube-controller-manager.yaml
    sed -i 's#--listen-metrics-urls=http://127.0.0.1:2381#--listen-metrics-urls=http://0.0.0.0:2381#' /etc/kubernetes/manifests/etcd.yaml

    # kube-proxyのmetricsBindAddressも同様に127.0.0.1相当(空文字列 = デフォルト
    # 127.0.0.1:10249)のためPrometheusから到達できない。ConfigMapはクラスタ全体で
    # 共有のため全control-planeノードから冪等にpatchしてよい。DaemonSetの再起動は
    # 変更があった場合のみ行う。
    export KUBECONFIG=/etc/kubernetes/admin.conf
    current_metrics_bind=$(kubectl get configmap kube-proxy -n kube-system -o jsonpath='{.data.config\.conf}' | grep -oP 'metricsBindAddress:\s*"\K[^"]*' || true)
    if [ "$current_metrics_bind" != "0.0.0.0:10249" ]; then
      kubectl get configmap kube-proxy -n kube-system -o yaml \
        | sed 's/metricsBindAddress: ""/metricsBindAddress: "0.0.0.0:10249"/' \
        | kubectl apply -f -
      kubectl rollout restart daemonset/kube-proxy -n kube-system
    fi
  SCRIPT
}

locals {
  secret_dir          = "/dev/shm/k8s-control-plane-secrets"
  secret_stage_script = file("${path.module}/../../../lib/secret-stage.sh")
}

resource "null_resource" "disable_swap" {
  triggers = {
    host = var.host
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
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
    content     = var.sudo_password
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- bash -c 'swapoff -a; sed -i \"/swap/d\" /etc/fstab; echo swap disabled' < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}

resource "null_resource" "control_plane" {
  depends_on = [null_resource.disable_swap]

  triggers = {
    host                 = var.host
    control_plane_script = sha256(local.control_plane_script)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = var.ssh_private_key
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
    content     = var.sudo_password
    destination = "${local.secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.control_plane_script
    destination = "/tmp/k8s-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      # join 用の値は triggers の対象外にするため、実行時環境変数で渡す。
      # sudo パスワードは tmpfs のファイルから標準入力で渡す(#441)。
      "sudo -S env SECRET_STAGE_DIR=${local.secret_dir} bash /tmp/k8s-secret-stage.sh run -- env JOIN_TOKEN='${var.join_token}' JOIN_CA_CERT_HASH='${var.join_ca_cert_hash}' JOIN_CERTIFICATE_KEY='${var.join_certificate_key}' bash /tmp/k8s-setup.sh < ${local.secret_dir}/sudo-pass; rc=$?; rm -f /tmp/k8s-setup.sh /tmp/k8s-secret-stage.sh; exit $rc",
    ]
  }
}
