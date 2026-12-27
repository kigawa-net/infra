# CI verification marker: in-cluster runner (CI_IN_CLUSTER)
data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "sudo_password" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.sudo_password_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

# control_plane_host が空の場合はトークンを空で返す → モジュール側でinitを実行
# 設定されている場合はSSHしてjoin情報を取得 (SSH失敗時も空で返す)
data "external" "join_info" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.control_plane_host}" ]; then
      printf '{"token":"","ca_cert_hash":"","certificate_key":""}'; exit 0
    fi

    ssh_key=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
    sudo_pass=$(bws_get_value "${var.sudo_password_bitwarden_id}") || exit 1
    tmpkey=$(mktemp)
    chmod 600 "$tmpkey"
    printf '%s\n' "$ssh_key" > "$tmpkey"

    ssh \
      -i "$tmpkey" \
      -o StrictHostKeyChecking=no \
      -o BatchMode=yes \
      -o ConnectTimeout=10 \
      "${var.control_plane_ssh_user}@${var.control_plane_host}" \
      "sudo -S -p \"\" bash -c 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; cp_host=\$(hostname -s); for dead_ip in ${var.remove_dead_control_plane_ips}; do dead_id=\$(kubectl --kubeconfig=/etc/kubernetes/admin.conf exec -n kube-system etcd-\$cp_host -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key member list 2>/dev/null | grep \$dead_ip | cut -d, -f1 | tr -d \" \"); if [ -n \"\$dead_id\" ]; then for attempt in 1 2 3; do kubectl --kubeconfig=/etc/kubernetes/admin.conf exec -n kube-system etcd-\$cp_host -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key member remove \"\$dead_id\" && break; sleep 3; done; fi; done' 2>&1" <<<"$sudo_pass" >&2 || true

    full_cmd=$(ssh \
      -i "$tmpkey" \
      -o StrictHostKeyChecking=no \
      -o BatchMode=yes \
      -o ConnectTimeout=10 \
      "${var.control_plane_ssh_user}@${var.control_plane_host}" \
      "sudo -S -p \"\" bash -c 'cert=\$(kubeadm init phase upload-certs --upload-certs 2>&1 | grep -oE \"[0-9a-f]{64}\"); echo \"\$(kubeadm token create --print-join-command 2>/dev/null) --control-plane --certificate-key \$cert\"' 2>/dev/null" <<<"$sudo_pass" 2>/dev/null) || true

    rm -f "$tmpkey"

    token=$(printf '%s' "$full_cmd"    | grep -oP '(?<=--token )\S+' || echo "")
    hash=$(printf '%s' "$full_cmd"     | grep -oP '(?<=--discovery-token-ca-cert-hash )\S+' || echo "")
    cert_key=$(printf '%s' "$full_cmd" | grep -oP '(?<=--certificate-key )\S+' || echo "")
    printf '{"token":"%s","ca_cert_hash":"%s","certificate_key":"%s"}' "$token" "$hash" "$cert_key"
  EOT
  ]
}

module "control_plane" {
  source = "../modules/k8s-control-plane"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  k8s_version      = var.k8s_version
  k8s_endpoint     = var.k8s_endpoint
  pod_network_cidr = var.pod_network_cidr
  cni_manifest_url = var.cni_manifest_url

  join_token           = data.external.join_info.result.token
  join_ca_cert_hash    = data.external.join_info.result.ca_cert_hash
  join_certificate_key = data.external.join_info.result.certificate_key
}

# BGP は FRR (#210)。k8s1・k8s2・k8s4 は、2026-10-06 に BIRD から FRR へ移行済み。
# 切り替えの手順と実施結果は hardware/modules/bgp-frr/RUNBOOK-step2-k8s1.md。
module "bgp" {
  depends_on = [module.control_plane]
  source     = "../modules/bgp-frr"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  bgp_router_id   = var.server_ip
  bgp_local_as    = var.bgp_local_as
  bgp_peers       = var.bgp_peers
  advertised_vips = var.dns_vip != "" ? [var.dns_vip] : []

  # BGP デーモン/OS が止まった control-plane の経路を、既定(hold 180 秒)より早く撤回する (issue #232)。
  # iBGP のメッシュ(k8s1/k8s2/k8s4)だけに適用する。外部の eBGP ピアには適用しない。
  ibgp_keepalive_seconds = 3
  ibgp_hold_seconds      = 9

  # BIRD の protocol direct 相当。API VIP は kube-vip の保持ノードで直結経路になる。
  # 192.168.1.0/24 は worker の LAN。bao-02/03 へ eBGP で広告する(下の external_bgp_peers)。export は、BGP の RIB に入っていないと効かない。
  redistribute_connected_prefixes = ["10.0.0.0/24", "10.0.0.100/32", "10.0.0.254/32", "192.168.1.0/24"]
  # OpenBao の bao-02 / bao-03(EasyTier のオーバーレイ上の eBGP。設計: hardware/modules/frr-overlay-peer)。
  # 相手へは 10.0.0.0/24 と 192.168.1.0/24 だけを出し、相手からは何も取り込まない。k8s1 は、まだ外部の peer を持たない(初めての eBGP)。
  external_bgp_peers = concat(var.easytier_enabled ? [
    {
      local_ip        = trimsuffix(var.easytier_overlay_address, "/24")
      local_as        = var.inuyama_asn
      neighbor_ip     = "10.250.0.1"
      neighbor_as     = 65041
      import_prefixes = []
      export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
    },
    {
      local_ip        = trimsuffix(var.easytier_overlay_address, "/24")
      local_as        = var.inuyama_asn
      neighbor_ip     = "10.250.0.31"
      neighbor_as     = 65042
      import_prefixes = []
      export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
    },
    ] : [],
    # GRE トンネル内の eBGP(bao-02 / bao-03。設計: docs/frr-gre-overlay-design.md §7 の 3)。Overlay 上の peer と並走する。
    # **必ず、リストの最後に足すこと**(添字で EXT-<添字> の名前が決まる)。bao 側が取り込んだ経路の送信元は、bao 側の SET-SRC で固定する。
    var.easytier_enabled && var.gre_overlay_enabled ? [
      {
        local_ip        = "172.31.250.3"
        local_as        = var.inuyama_asn
        neighbor_ip     = "172.31.250.2"
        neighbor_as     = 65041
        import_prefixes = []
        export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
      },
      {
        local_ip        = "172.31.250.9"
        local_as        = var.inuyama_asn
        neighbor_ip     = "172.31.250.8"
        neighbor_as     = 65042
        import_prefixes = []
        export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
      },
    ] : [],
  )
  # 同一ホストの kube-vip との BGP は FRR では張れない (bgp-frr の README 参照)。VIP は直結経路で伝搬する。
  enable_kube_vip_peer = false
  # k8s1 のカーネルには 172.31.254.2/32 dev wg1 が既にあるため、next-hop 補助経路は不要。
  ionos_nexthop_helper_interface = ""
  # FRR の起動前に BIRD の static Pod を止める。
  stop_bird = true
}

module "kube_vip" {
  depends_on = [module.control_plane]
  source     = "../modules/kube-vip"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  vip_address   = var.kube_vip_address
  interface     = var.kube_vip_interface
  api_server_ip = var.kube_vip_api_server_ip
  enabled       = var.kube_vip_enabled
  health_peers  = var.kube_vip_health_peers
}

locals {
  knot_zones = {
    "kigawa.net"  = file("${path.module}/../zones/kigawa.net.zone")
    "onemc.world" = file("${path.module}/../zones/onemc.world.zone")
  }
}

module "knot" {
  depends_on = [module.control_plane]
  source     = "../modules/knot"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  zones = local.knot_zones
}

module "knot_resolver" {
  depends_on = [module.knot]
  source     = "../modules/knot-resolver"

  host                      = var.server_ip
  ssh_user                  = var.ssh_user
  ssh_private_key           = data.external.ssh_key.result.value
  sudo_password             = data.external.sudo_password.result.value
  dns_vip                   = var.dns_vip
  additional_listen_address = var.host
  zones_reload_trigger      = sha256(join("", values(local.knot_zones)))
}

module "wireguard" {
  count  = var.wireguard_server_public_key != "" ? 1 : 0
  source = "../modules/wireguard"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  wireguard_address  = var.wireguard_address
  server_public_key  = var.wireguard_server_public_key
  server_endpoint    = var.wireguard_server_endpoint
  server_allowed_ips = var.wireguard_server_allowed_ips
}

module "wireguard_ionos" {
  count  = var.wireguard_ionos_server_public_key != "" ? 1 : 0
  source = "../modules/wireguard"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  wireguard_interface               = var.wireguard_ionos_interface
  wireguard_address                 = var.wireguard_ionos_address
  server_public_key                 = var.wireguard_ionos_server_public_key
  server_endpoint                   = var.wireguard_ionos_server_endpoint
  server_allowed_ips                = var.wireguard_ionos_server_allowed_ips
  delete_autogenerated_kernel_route = true
}

# wg1 の wg-quick の設定(/etc/wireguard/wg1.conf)に `Table = off` を、**インターフェースを再起動せずに**追記する(kigawa-net/infra#238)。
# wg-quick が起動のたびに AllowedIPs から作る自動経路(`10.250.0.0/24 dev wg1 scope link` など)が、EasyTier の tun0 より優先され、
# VIP(192.168.1.200)を持つ k8s1 に届いた 10.250.0.0/24 宛のパケットが wg1 に流れていた。設定は、次に wg-quick が起動するとき(再起動)から効く。
# Table = off で消える IONOS 本体への経路(172.31.254.2/32)は、PostUp で明示的に足す(k8s2 の wireguard_ionos の extra_post_up と同じ)。
module "wg_conf_table_off" {
  depends_on = [module.wireguard_ionos]
  source     = "../modules/wg-conf-table-off"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  interfaces = {
    (var.wireguard_ionos_interface) = {
      # Table = off で消える IONOS 本体への経路に加え、LAN 発(送信元 10.0.0.0/24。kube-vip の VIP を含む)で
      # WireGuard ピア(CI ランナー等)宛の通信の戻りを、k8s4 経由にする(#672)。k8s1 が VIP を保持すると、その返信は
      # デフォルト経路(自宅ルーター)に出て届かない。IONOS の k8s1 ピアは 172.31.254.11/32 のみ許可のため、自ノードの
      # wg1 から出すと送信元 10.0.0.x が破棄される。k8s4 の peer は 10.0.0.0/24 を許可しているため、k8s4 経由で往復が揃う。
      # table 200 は FRR の再配布対象外(connected の許可リストのみ)。PostUp が失敗すると wg1 が上がらなくなるため、`|| true`。
      post_up = concat(
        [for r in var.wireguard_ionos_server_allowed_ips : "ip route replace ${r} dev %i"],
        [
          "ip route replace 172.31.254.0/24 via ${var.ionos_return_gateway} table 200 || true",
          "ip rule del from 10.0.0.0/24 to 172.31.254.0/24 lookup 200 priority 101 2>/dev/null || true",
          "ip rule add from 10.0.0.0/24 to 172.31.254.0/24 lookup 200 priority 101 || true",
        ],
      )
    }
  }
}

module "keepalived" {
  source = "../modules/keepalived"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  interface         = var.kube_vip_interface
  virtual_router_id = 1
  priority          = 110
  virtual_ip        = var.gateway_vip
  state             = "MASTER"

  # Core Router VIP (#241 Phase 2)。LAN(192.168.1.0/24)側の仮想コアルーターの next-hop。
  extra_instances = [{
    name              = "VI_CORE"
    virtual_router_id = 2
    priority          = 110
    state             = "MASTER"
    virtual_ip        = var.core_router_vip
  }]
}

# journald の上限(/ の枯渇対策、issue #254)。
module "journald_limit" {
  source = "../modules/journald-limit"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# systemd-networkd が、外部のポリシールールと経路を、再起動のたびに消さないようにする(kigawa-net/infra#238)。
# 2026-10-21、k8s2 の networkd の再起動で、wg1 の PostUp のポリシールール(#282)が消え、IONOS から VIP と k8s2 に届かなくなった。
# networkd は再起動しない(次の起動から有効)。
module "networkd_keep_foreign" {
  source = "../modules/networkd-keep-foreign"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

module "node_exporter" {
  source = "../modules/node-exporter"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  # manifests-guard(/etc/kubernetes/manifests の余分なファイルの検知、issue #263)のメトリクスを、Prometheus へ出す。
  # manifests-guard モジュールの textfile_dir(既定は同じ値)と合わせること。
  textfile_directory = "/var/lib/node_exporter/textfile"
}

# /etc/kubernetes/manifests の余分なファイル(.bak など)と、pod 名の重複を検知する。検知するだけで、ファイルは触らない (issue #263)。
module "manifests_guard" {
  source = "../modules/manifests-guard"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

module "dual_stack_network" {
  source = "../modules/dual-stack-network"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  interface       = var.kube_vip_interface
  primary_cidr    = "${var.host}/24"
  primary_gateway = "192.168.1.1"
  secondary_cidr  = "${var.server_ip}/24"
  nameservers     = ["192.168.1.1", "10.0.0.1"]
}

# 内部ドメイン(kigawa.net など)を、kresd に向ける。ノードは、自宅ルーターで k8s.kigawa.net を引いており、
# ルーターの上流(k8s2)が止まると、kubelet が API に繋がらなくなった(2026-10-04)。
module "node_dns" {
  source = "../modules/node-dns"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# EasyTier のネットワーク Secret(bws から読む。空なら止める)
data "external" "easytier_network_secret" {
  count = var.easytier_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.easytier_network_secret_bitwarden_id}" ]; then echo "easytier_network_secret_bitwarden_id が未設定" >&2; exit 1; fi
    value=$(bws_get_value "${var.easytier_network_secret_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "easytier_network_secret: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

# credential 認証のエッジが使う秘密鍵(bws から読む。ID が空のときは Bitwarden に触れず、何も作らない)
data "external" "easytier_credential_secret" {
  count = var.easytier_enabled && var.easytier_credential_secret_bitwarden_id != "" ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.easytier_credential_secret_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "easytier_credential_secret: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

# Inuyama(NAT 配下)の Overlay ノード。公開 Peer 2 台へ接続する。WireGuard・FRR・BGP・Kubernetes には触れない。
# control-plane は ufw を使わないため、Overlay からの受信は、modules/overlay-firewall(iptables)で、easytier より先に許可リスト制にする(既定は何も許可しない)。
module "overlay_firewall" {
  source = "../modules/overlay-firewall"
  count  = var.easytier_enabled ? 1 : 0

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  overlay_cidr     = "${cidrhost(var.easytier_overlay_address, 0)}/${split("/", var.easytier_overlay_address)[1]}"
  overlay_allow    = concat(var.easytier_overlay_allow, var.gre_overlay_enabled ? ["gre"] : [])
  snat_source_cidr = var.easytier_snat_source_cidr
  # GRE から入った(送信元が 10.250.0.x の)bao の通信を、EASYTIER-OVERLAY の DROP に当てない(#463)
  exempt_ifaces = var.gre_overlay_enabled ? ["gre-bao+"] : []
}

module "easytier" {
  source     = "../modules/easytier"
  count      = var.easytier_enabled ? 1 : 0
  depends_on = [module.overlay_firewall]

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  easytier_version    = var.easytier_version
  easytier_sha256     = var.easytier_sha256
  secure_mode_enabled = var.easytier_secure_mode_enabled
  network_name        = var.easytier_network_name
  # secure 有効時は credential 認証のエッジ(secret なし)。無効時は従来どおり secret 方式で、描画内容は変わらない。
  network_secret    = var.easytier_secure_mode_enabled ? null : data.external.easytier_network_secret[0].result.value
  credential_secret = var.easytier_secure_mode_enabled && var.easytier_credential_secret_bitwarden_id != "" ? data.external.easytier_credential_secret[0].result.value : null
  overlay_address   = var.easytier_overlay_address
  peers             = var.easytier_peers
}

# Overlay 上の GRE トンネル(設計: docs/frr-gre-overlay-design.md §2〜§3)。gre_overlay_enabled = false のときは何も作らない。
# gre の許可は、overlay_firewall の overlay_allow に足す(有効なときだけ)。
module "gre_overlay" {
  source     = "../modules/gre-overlay-tunnel"
  count      = var.easytier_enabled && var.gre_overlay_enabled ? 1 : 0
  depends_on = [module.overlay_firewall]

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  tunnels = [
    { name = "bao02", local = "10.250.0.12", remote = "10.250.0.1", address = "172.31.250.3/31" },
    { name = "bao03", local = "10.250.0.12", remote = "10.250.0.31", address = "172.31.250.9/31" },
  ]
}

# unattended-upgrades → needrestart が containerd.service を再起動するのを防ぐ(2026-12-19)。
# needrestart はコンテナ内プロセスを containerd.service に帰属させてしまい、自動更新のたびに
# CRI を約13秒不通にする(worker4 は 12-16/17/19、k8s4 は 12-18 06:49:58 に再起動し、
# 後者は Node Ready フラップ 06:50:06 と一致)。本当に必要な再起動はメンテナンス時に手動で行う。
module "needrestart_exclude" {
  source = "../modules/needrestart-exclude"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
  units           = ["containerd.service"]
}
