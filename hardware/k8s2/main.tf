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

# etcd のバックアップ用の R2 の認証情報 (issue #189)。ID が空のときは、Bitwarden に触れない。
data "external" "etcd_backup_r2" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    key_id=""
    secret=""
    if [ -n "${var.etcd_backup_r2_access_key_bitwarden_id}" ] && [ -n "${var.etcd_backup_r2_secret_bitwarden_id}" ]; then
      key_id=$(bws_get_value "${var.etcd_backup_r2_access_key_bitwarden_id}") || exit 1
      secret=$(bws_get_value "${var.etcd_backup_r2_secret_bitwarden_id}") || exit 1
    fi
    jq -n --arg key_id "$key_id" --arg secret "$secret" '{"key_id": $key_id, "secret": $secret}'
  EOT
  ]
}

data "external" "join_info" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    ssh_key=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
    sudo_pass=$(bws_get_value "${var.sudo_password_bitwarden_id}") || exit 1
    tmpkey=$(mktemp)
    chmod 600 "$tmpkey"
    printf '%s\n' "$ssh_key" > "$tmpkey"

    ssh \
      -i "$tmpkey" \
      -o StrictHostKeyChecking=no \
      -o BatchMode=yes \
      "${var.control_plane_ssh_user}@${var.control_plane_host}" \
      "sudo -S -p \"\" bash -c 'export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; cp_host=\$(hostname -s); for dead_ip in ${var.remove_dead_control_plane_ips}; do dead_id=\$(kubectl --kubeconfig=/etc/kubernetes/admin.conf exec -n kube-system etcd-\$cp_host -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key member list 2>/dev/null | grep \$dead_ip | cut -d, -f1 | tr -d \" \"); if [ -n \"\$dead_id\" ]; then for attempt in 1 2 3; do kubectl --kubeconfig=/etc/kubernetes/admin.conf exec -n kube-system etcd-\$cp_host -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key member remove \"\$dead_id\" && break; sleep 3; done; fi; done' 2>&1" <<<"$sudo_pass" >&2 || true

    full_cmd=$(ssh \
      -i "$tmpkey" \
      -o StrictHostKeyChecking=no \
      -o BatchMode=yes \
      "${var.control_plane_ssh_user}@${var.control_plane_host}" \
      "sudo -S -p \"\" bash -c 'cert=\$(kubeadm init phase upload-certs --upload-certs 2>&1 | grep -oE \"[0-9a-f]{64}\"); echo \"\$(kubeadm token create --print-join-command 2>/dev/null) --control-plane --certificate-key \$cert\"' 2>/dev/null" <<<"$sudo_pass")

    rm -f "$tmpkey"

    token=$(printf '%s' "$full_cmd"    | grep -oP '(?<=--token )\S+')
    hash=$(printf '%s' "$full_cmd"     | grep -oP '(?<=--discovery-token-ca-cert-hash )\S+')
    cert_key=$(printf '%s' "$full_cmd" | grep -oP '(?<=--certificate-key )\S+')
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

  k8s_version  = var.k8s_version
  k8s_endpoint = var.k8s_endpoint

  join_token           = data.external.join_info.result.token
  join_ca_cert_hash    = data.external.join_info.result.ca_cert_hash
  join_certificate_key = data.external.join_info.result.certificate_key
}

# BIRD から FRR へ移行する (#210)。k8s1 は移行済み。手順は hardware/modules/bgp-frr/RUNBOOK-step2-k8s1.md。
# マージ前に必ず手順書を読み、合意した時間に行うこと。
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
  # 同一ホストの kube-vip との BGP は FRR では張れない (bgp-frr の README 参照)。VIP は直結経路で伝搬する。
  enable_kube_vip_peer = false
  # k8s2 のカーネルには、wireguard の extra_post_up で 172.31.254.2/32 dev wg1 が既にあるため、next-hop 補助経路は不要。
  ionos_nexthop_helper_interface = ""
  # FRR の起動前に BIRD の static Pod を止める。
  stop_bird = true

  # k8s4(inuyama)の冗長化として、k8s2もionosと直接eBGPを張る2本目の
  # ゲートウェイにする(issue #116)。k8s4が落ちてもこのセッション経由で
  # ionos<->クラスタLANの経路を維持できる。
  external_bgp_peers = concat([
    {
      local_ip        = trimsuffix(var.wireguard_ionos_address, "/32")
      local_as        = var.inuyama_asn
      neighbor_ip     = "172.31.254.2"
      neighbor_as     = var.ionos_bgp_as
      import_prefixes = ["172.31.254.0/24"] # ionos配下のWireGuardピア(k8s1/soichiro等)への復路
      export_prefixes = ["10.0.0.0/16"]
    },
    # IONOS との専用リンク(kigawa-net/infra#238)。IONOS の予備経路として、10.0.0.0/24 を広告する。
    # ionos_link_import_enabled = true(切り替え後)のとき、IONOS から 172.31.254.0/24 と Soichiro の管理 IP を取り込む。
    # これは、k8s4 の専用リンクが落ちたときの、Inuyama → IONOS の戻りのフォールバック: k8s4 が取り込んだ経路は local-preference 200、
    # こちらは既定の 100 なので、k8s1 などの Inuyama のノードは、通常は k8s4 を使い、k8s4 の経路が消えたときだけ、k8s2 を使う
    # (iBGP で local-preference が伝わる)。k8s2 自身の通信は、この eBGP の経路(距離 20)で、専用リンクから出る。
    {
      local_ip        = trimsuffix(var.ionos_link_address, "/30")
      local_as        = var.inuyama_asn
      neighbor_ip     = var.ionos_link_peer_address
      neighbor_as     = var.ionos_bgp_as
      import_prefixes = var.ionos_link_import_enabled ? ["172.31.254.0/24", "10.255.10.12/32"] : []
      export_prefixes = ["10.0.0.0/24"]
    },
    ],
    # OpenBao の bao-02 / bao-03(EasyTier のオーバーレイ上の eBGP。設計: hardware/modules/frr-overlay-peer)。
    # 相手へは 10.0.0.0/24 と 192.168.1.0/24 だけを出し、相手からは何も取り込まない。**必ず、リストの最後に足すこと**(添字で EXT-<添字> が決まる)。
    var.easytier_enabled ? [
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
        local_ip        = "172.31.250.5"
        local_as        = var.inuyama_asn
        neighbor_ip     = "172.31.250.4"
        neighbor_as     = 65041
        import_prefixes = []
        export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
      },
      {
        local_ip        = "172.31.250.11"
        local_as        = var.inuyama_asn
        neighbor_ip     = "172.31.250.10"
        neighbor_as     = 65042
        import_prefixes = []
        export_prefixes = ["10.0.0.0/24", "192.168.1.0/24"]
      },
    ] : [],
  )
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
  health_peers  = var.kube_vip_health_peers
}

# etcd の定期スナップショットを、age で暗号化して R2 に置く (issue #189)。k8s2 は、ディスクの空きが
# 最も大きい(98 GB)ので、ここで取る。etcd_backup_enabled が false の間は、何も入れない。
module "etcd_backup" {
  depends_on = [module.control_plane]
  source     = "../modules/etcd-backup"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  node_name     = "k8s2"
  enabled       = var.etcd_backup_enabled
  age_recipient = var.etcd_backup_age_recipient
  # data "external" の result は、sensitive にならない(terraform show に出る)ので、ここで包む
  r2_access_key_id     = sensitive(data.external.etcd_backup_r2.result.key_id)
  r2_secret_access_key = sensitive(data.external.etcd_backup_r2.result.secret)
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

  # AllowedIPs(172.31.254.0/24)から wg-quick が作る `172.31.254.0/24 dev wg1` を、ノード / wg-quick の再起動後も作らせない。
  # この経路を bird が kernel から取り込んで iBGP に広告すると、k8s1 / k8s4 が k8s2 経由を選び、IONOS の k8s2 ピア(AllowedIPs は
  # 172.31.254.12/32 のみ)で戻りが破棄された(2026-10-05)。IONOS 本体への経路は PostUp で足す(eBGP の到達性)。
  table_off = true
  extra_post_up = [
    "ip route add 172.31.254.2/32 dev %i",
    # LAN 発(送信元 10.0.0.0/24)で IONOS 宛の通信だけ、k8s4 経由にする(戻りの経路。詳細は variables.tf の ionos_return_gateway)。
    # k8s2 の eBGP(送信元 172.31.254.12)には、影響しない。PostUp が失敗すると wg1 が上がらなくなるため、すべて `|| true`。
    "ip rule del from 10.0.0.0/24 to 172.31.254.2/32 lookup 200 priority 100 2>/dev/null || true",
    "ip route replace 172.31.254.2/32 via ${var.ionos_return_gateway} dev ${var.kube_vip_interface} table 200 || true",
    "ip rule add from 10.0.0.0/24 to 172.31.254.2/32 lookup 200 priority 100 || true",
    # LAN 発(送信元 10.0.0.0/24。kube-vip の VIP を含む)で WireGuard ピア(CI ランナー等)宛の通信も、k8s4 経由にする(#672)。
    # k8s2 が VIP を保持すると、その返信はデフォルト経路(自宅ルーター)に出て届かない。IONOS の k8s2 ピアは
    # 172.31.254.12/32 のみ許可のため、自ノードの wg1 から出すと送信元 10.0.0.x が破棄される。k8s4 の peer は
    # 10.0.0.0/24 を許可しているため、k8s4 経由で往復が揃う。table 200 は FRR の再配布対象外(connected の許可リストのみ)。
    "ip rule del from 10.0.0.0/24 to 172.31.254.0/24 lookup 200 priority 101 2>/dev/null || true",
    "ip route replace 172.31.254.0/24 via ${var.ionos_return_gateway} table 200 || true",
    "ip rule add from 10.0.0.0/24 to 172.31.254.0/24 lookup 200 priority 101 || true",
  ]
}

# IONOS との専用リンク(kigawa-net/infra#238)。peer は IONOS の 1 つだけ、AllowedIPs = 0.0.0.0/0、Table = off(経路は BGP に任せる)。
# stage 1: 経路は広告するだけで、IONOS の経路は取り込まない(import なし)。IONOS のカーネルの経路(wg0)が主のままで、データには影響しない。
# wireguard module は /tmp/wireguard-setup.sh を共有するので、他の wireguard module(wg0 / wg1)の後に直列で実行する。
module "wireguard_ionos_link" {
  count      = var.wireguard_ionos_server_public_key != "" ? 1 : 0
  source     = "../modules/wireguard"
  depends_on = [module.wireguard, module.wireguard_ionos]

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  wireguard_interface = var.ionos_link_interface
  wireguard_address   = var.ionos_link_address
  server_public_key   = var.wireguard_ionos_server_public_key
  server_endpoint     = var.ionos_link_endpoint
  server_allowed_ips  = ["0.0.0.0/0"]

  # AllowedIPs = 0.0.0.0/0 から、wg-quick が既定経路を作らないようにする(経路は BGP が決める)
  table_off = true
}

module "keepalived" {
  source = "../modules/keepalived"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  interface         = var.kube_vip_interface
  virtual_router_id = 1
  priority          = 100
  virtual_ip        = var.gateway_vip
  state             = "BACKUP"

  # Core Router VIP (#241 Phase 2)。LAN(192.168.1.0/24)側の仮想コアルーターの next-hop。
  extra_instances = [{
    name              = "VI_CORE"
    virtual_router_id = 2
    priority          = 100
    state             = "BACKUP"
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

# MAAS の Rack コントローラー(kigawa-net/infra#207、docs/maas-design.md)。maas_rack_enabled = false(既定)のときは、何もしない。
# data "external" の result は sensitive にならない(terraform show に出る)ので、module に渡すときに sensitive() で包む。
data "external" "maas_secret" {
  count = var.maas_rack_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.maas_secret_bitwarden_id}") || exit 1
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

module "maas_rack" {
  source = "../modules/maas-rack"

  enabled           = var.maas_rack_enabled
  maas_version      = var.maas_rack_version
  host              = var.server_ip
  ssh_user          = var.ssh_user
  ssh_private_key   = data.external.ssh_key.result.value
  sudo_password     = data.external.sudo_password.result.value
  maas_secret       = var.maas_rack_enabled ? sensitive(data.external.maas_secret[0].result.value) : ""
  lan_address       = var.maas_rack_lan_address
  dhcp_peer_address = var.maas_rack_dhcp_peer_address
}

module "node_exporter" {
  source = "../modules/node-exporter"

  host            = var.server_ip
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  # etcd のバックアップ(etcd-backup)と、manifests-guard のメトリクスを、Prometheus へ出す (issue #189、#263)。
  # etcd-backup / manifests-guard モジュールの textfile_dir(既定は同じ値)と合わせること。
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
    { name = "bao02", local = "10.250.0.13", remote = "10.250.0.1", address = "172.31.250.5/31" },
    { name = "bao03", local = "10.250.0.13", remote = "10.250.0.31", address = "172.31.250.11/31" },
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
