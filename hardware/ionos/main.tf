locals {
  haproxy_enabled = var.inuyama_ingress_vip != "" || var.minecraft_backend_vip != ""

  inuyama_prefix_list_rules = concat(
    [for index, prefix in var.inuyama_accepted_prefixes : format("ip prefix-list INUYAMA-IN seq %d permit %s", (index + 1) * 10, prefix)],
    ["ip prefix-list INUYAMA-IN seq 999 deny 0.0.0.0/0 le 32"],
  )
  ionos_prefix_list_rules = concat(
    [for index, prefix in var.ionos_advertised_prefixes : format("ip prefix-list IONOS-OUT seq %d permit %s", (index + 1) * 10, prefix)],
    # Soichiro から学習した管理 IP(/32)を Inuyama(k8s4)へ再広告する。`network` 文は出さない
    # (IONOS 自身が発生源ではなく、BGP で学習した経路を中継するだけのため)。
    var.soichiro_wireguard_public_key != "" ? [for index, prefix in var.soichiro_accepted_prefixes : format("ip prefix-list IONOS-OUT seq %d permit %s", 500 + (index + 1) * 10, prefix)] : [],
    ["ip prefix-list IONOS-OUT seq 999 deny 0.0.0.0/0 le 32"],
  )

  # Soichiro 専用の prefix-list。Soichiro からは管理 IP の /32 だけを受け取り、
  # Soichiro へは Inuyama のネットワーク(inuyama_accepted_prefixes)だけを渡す。
  soichiro_prefix_list_rules = concat(
    [for index, prefix in var.soichiro_accepted_prefixes : format("ip prefix-list SOICHIRO-IN seq %d permit %s", (index + 1) * 10, prefix)],
    ["ip prefix-list SOICHIRO-IN seq 999 deny 0.0.0.0/0 le 32"],
    [for index, prefix in var.inuyama_accepted_prefixes : format("ip prefix-list SOICHIRO-OUT seq %d permit %s", (index + 1) * 10, prefix)],
    ["ip prefix-list SOICHIRO-OUT seq 999 deny 0.0.0.0/0 le 32"],
  )
  ionos_network_statements = concat(
    [for prefix in var.ionos_advertised_prefixes : "  network ${prefix}"],
    # k8s4(Inuyama)は、IONOS が許可する 10.0.0.0/24 を BGP で渡さない(k8s4 の export は 10.0.0.0/16 の完全一致)ため、
    # IONOS の BGP テーブルには Inuyama のネットワークが無く、Soichiro に渡せない。
    # IONOS 自身が持つカーネル経路(10.0.0.0/24 dev wg0、WireGuard の AllowedIPs 由来)を、Soichiro 向けにだけ発生させる。
    # IONOS-OUT(Inuyama / Oracle 向け)は 10.0.0.0/24 を許可しないので、他のピアには漏れない。
    var.soichiro_wireguard_public_key != "" ? [for prefix in var.inuyama_accepted_prefixes : "  network ${prefix}"] : [],
  )

  k8s_wireguard_peers = concat(
    var.k8s1_wireguard_public_key != "" ? [{
      public_key           = var.k8s1_wireguard_public_key
      allowed_ips          = ["${var.k8s1_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
    # 【重要】k8s2に10.0.0.0/24を割り当てるとk8s4のピアエントリ
    # (下記、同じ10.0.0.0/24を保持)と重複し、WireGuardの暗号鍵ルーティング
    # テーブル(cryptokey routing table)は同一プレフィックスを複数ピアに
    # 割り当てられないため、後から設定されたピアが優先されてしまう。
    # これによりk8s4からの10.0.0.x送信元パケットが送信元スプーフィング
    # チェックで拒否され、soichiro等への中継が全滅する実害が発生した
    # (issue #121で発見)。k8s2はBGP制御プレーンの冗長化(eBGPセッション
    # 確立)のみを目的とし、データプレーンの中継(10.0.0.0/24)はk8s4が
    # 引き続き専有する。真のデータプレーン冗長化には動的な切り替え機構が
    # 別途必要。
    var.k8s2_wireguard_public_key != "" ? [{
      public_key           = var.k8s2_wireguard_public_key
      allowed_ips          = ["${var.k8s2_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
    # OneServerMC/infra の GitHub Actions(ubuntu-latest)が hardware/soichiro の
    # terraform apply 時に k8s1 へ到達する(kubeadm join token取得)ための静的ピア。
    # ephemeralなrunnerでSSH公開鍵を都度取得できないため、事前生成した固定鍵を使う。
    [{
      public_key           = var.ci_runner_wireguard_public_key
      allowed_ips          = ["${var.ci_runner_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }],
    # kigawa-net/infra自身のGitHub Actions(ubuntu-latest)が terraform apply
    # 実行時にk8s1/k8s2/k8s4等(プライベートIP)へ到達するための静的ピア。
    # OneServerMC/infra用のci_runner_wireguard_*とは別の専用ピア。
    [{
      public_key           = var.kigawa_infra_ci_runner_wireguard_public_key
      allowed_ips          = ["${var.kigawa_infra_ci_runner_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }],
    # kigawa-net-k8s のPR CI(GitHub-hosted ubuntu-latest)がWireGuardトンネル経由で
    # k8s.kigawa.net(10.0.0.100:6443)へ接続するための静的ピア。他のCI用ピアとは別の専用ピア。
    [{
      public_key           = var.kigawa_net_k8s_ci_runner_wireguard_public_key
      allowed_ips          = ["${var.kigawa_net_k8s_ci_runner_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }],
    # kigawa-net/infra の Terraform CI(GitHub-hosted ubuntu-latest)が
    # platform/argocd-ci の apply 時に k8s API(10.0.0.100:6443)へ接続するための
    # 静的ピア。他のCI用ピアとは別の専用ピア。トークンは platform/argocd-ci の
    # 専用 ServiceAccount(infra-terraform-argocd-ci)のものを使う。
    [{
      public_key           = var.infra_terraform_k8sapi_wireguard_public_key
      allowed_ips          = ["${var.infra_terraform_k8sapi_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }],
    # Oracle Cloud(バックアップハブ)。Inuyama<->IONOS間のリンクが落ちた場合の
    # 迂回経路として、IONOS<->Oracle間を直接接続する。OracleはIONOSと同じく
    # 固定IPを持つゲートウェイのため、AllowedIPsにOracle自身のトンネルIPだけでなく
    # ホームサブネット(172.31.253.0/24)も含め、Oracle経由の中継を可能にする
    # (var.wireguard_peer_allowed_ipsでInuyama向けピアに10.0.0.0/24を含めているのと
    # 同じ考え方)。IONOS側からOracleへダイヤルする(Oracleは固定パブリックIPを持つ)。
    var.oracle_wireguard_public_key != "" ? [{
      public_key           = var.oracle_wireguard_public_key
      allowed_ips          = ["${var.oracle_wireguard_address}/32", var.oracle_home_subnet]
      endpoint             = var.oracle_wireguard_endpoint
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
    # Soichiro(Karmada の etcd #2 / control plane)。Soichiro 側から IONOS へ発信する(endpoint なし)。
    # 公開鍵は静的な値。AllowedIPs は、トンネル内 IP と、管理 IP(/32)だけ(他のピアと重複させない。issue #121)。
    var.soichiro_wireguard_public_key != "" ? [{
      public_key           = var.soichiro_wireguard_public_key
      allowed_ips          = concat(["${var.soichiro_wireguard_address}/32"], var.soichiro_accepted_prefixes)
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
    # bao-02(OpenBao の raft voter。IONOS の別 VPS)。Spoke から発信する(endpoint なし)。
    # 公開鍵が空の間は、ピアを出さない。AllowedIPs は bao-02 の /32 だけ(他のピアと重複させない。issue #121)。
    # BGP は話さない(経路は hardware/ionos の既存の 172.31.254.0/24 の広告と、wg0 の直結経路で足りる)。
    var.bao02_wireguard_public_key != "" ? [{
      public_key           = var.bao02_wireguard_public_key
      allowed_ips          = ["${var.bao02_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
    # bao-03(OpenBao の raft voter 3 台目、host-hye1)。bao-02 と同じ形(/32 だけ、BGP なし、endpoint なし)。
    var.bao03_wireguard_public_key != "" ? [{
      public_key           = var.bao03_wireguard_public_key
      allowed_ips          = ["${var.bao03_wireguard_address}/32"]
      endpoint             = ""
      persistent_keepalive = var.wireguard_persistent_keepalive
    }] : [],
  )

  # ゲートウェイごとの専用リンク(kigawa-net/infra#238)。var.gateway_links(k8s2 など、公開鍵を静的に持てるもの)に、
  # k8s4(Inuyama)のリンクを足す。k8s4 の公開鍵は Bitwarden 由来(data.external)なので、変数の既定値には書けない。
  # k8s4 のリンクは、wg0 の k8s4 の peer(var.wireguard_peer_allowed_ips)と並行して動く。stage 2 までは、経路を変えない
  # (IONOS のカーネルの経路 10.0.0.0/24 dev wg0 が主のまま)。
  gateway_links = concat(
    var.gateway_links,
    var.inuyama_gateway_link != null ? [{
      name            = var.inuyama_gateway_link.name
      address         = var.inuyama_gateway_link.address
      listen_port     = var.inuyama_gateway_link.listen_port
      peer_public_key = data.external.inuyama_wireguard_public_key.result.value
      peer_address    = var.inuyama_gateway_link.peer_address
      peer_asn        = var.inuyama_asn
      static_routes   = var.inuyama_gateway_link.static_routes
      local_pref      = var.inuyama_gateway_link.local_pref
    }] : [],
  )

  # k8s4(inuyama)は唯一のeBGPゲートウェイで単一障害点だったため、k8s2にも
  # 同じAS(inuyama_asn)で2本目のeBGPセッションを張り、冗長化する。
  gateway_bgp_peers = concat(
    # wg0 経由の k8s4 / k8s2 の neighbor は、local-preference を最も低くする(専用リンク経由の経路を、必ず優先する。
    # 切り替え後に、wg0 経由の古い経路が best になって、wg0 に戻ることを防ぐ)。経路は、カーネルの経路(距離 0)が優先なので、
    # 切り替え(wg0 のカーネルの経路の削除)までは、この設定は、経路の選択に影響しない。
    [{
      wg_address  = var.inuyama_wireguard_address
      interface   = var.wireguard_interface
      asn         = var.inuyama_asn
      in_list     = "INUYAMA-IN"
      out_list    = "IONOS-OUT"
      local_pref  = var.wg0_inuyama_local_pref
      fast_timers = false
    }],
    var.k8s2_wireguard_public_key != "" ? [{
      wg_address  = var.k8s2_wireguard_address
      interface   = var.wireguard_interface
      asn         = var.inuyama_asn
      in_list     = "INUYAMA-IN"
      out_list    = "IONOS-OUT"
      local_pref  = var.wg0_inuyama_local_pref
      fast_timers = false
    }] : [],
    # ゲートウェイごとの専用リンク(kigawa-net/infra#238)。peer は直結の /30 なので、next-hop が直結になる。
    # local-preference: k8s4 の専用リンク(200)が主、k8s2 の専用リンク(150)が予備。k8s4 のリンクが落ちると、BGP が k8s2 に移る。
    # timers 3 9: 障害の検出を約 9 秒にする(eBGP の既定は keepalive 60 秒 / hold 180 秒)。hold は、双方の小さい方で決まる。
    [for l in local.gateway_links : {
      wg_address  = l.peer_address
      interface   = l.name
      asn         = l.peer_asn
      in_list     = "INUYAMA-IN"
      out_list    = "IONOS-OUT"
      local_pref  = l.local_pref
      fast_timers = true
    }],
    # Oracle Cloud(バックアップハブ、AS65040)。IONOS-OUT/INUYAMA-INの既存
    # prefix-listがそのまま適用されるため、IONOSは172.31.254.0/24をOracleへ
    # 広告し、Oracle経由で学習した10.0.0.0/24(Inuyama<->Oracle間で既に確立
    # 済みのeBGPセッション経由で学習されたもの)を受け入れる、という迂回経路が
    # 自動的に構成される。
    var.oracle_wireguard_public_key != "" ? [{
      wg_address  = var.oracle_wireguard_address
      interface   = var.wireguard_interface
      asn         = var.oracle_asn
      in_list     = "INUYAMA-IN"
      out_list    = "IONOS-OUT"
      local_pref  = 0
      fast_timers = false
    }] : [],
    # Soichiro(AS65040とは別、AS65020)。専用の prefix-list を使う(管理 IP の /32 だけを受け取る)。
    var.soichiro_wireguard_public_key != "" ? [{
      wg_address  = var.soichiro_wireguard_address
      interface   = var.wireguard_interface
      asn         = var.soichiro_asn
      in_list     = "SOICHIRO-IN"
      out_list    = "SOICHIRO-OUT"
      local_pref  = 0
      fast_timers = false
    }] : [],
    # EasyTier overlay 経由の k8s4 neighbor (observation フェーズ)。設計: docs/easytier-bgp-migration-design.md
    [{
      wg_address  = var.easytier_overlay_k8s4_address
      interface   = var.easytier_interface_name
      asn         = var.inuyama_asn
      in_list     = "INUYAMA-IN"
      out_list    = "IONOS-OUT"
      local_pref  = 1
      fast_timers = false
    }],
  )

  wireguard_config = templatefile("${path.module}/templates/wg0.conf.tpl", {
    address     = var.wireguard_address
    listen_port = var.wireguard_listen_port
    mtu         = var.wireguard_mtu
    peers = concat([{
      public_key           = data.external.inuyama_wireguard_public_key.result.value
      allowed_ips          = var.wireguard_peer_allowed_ips
      endpoint             = var.inuyama_wireguard_endpoint
      persistent_keepalive = var.wireguard_persistent_keepalive
    }], local.k8s_wireguard_peers)
  })

  # ゲートウェイごとの専用リンクの設定(`#### <name>` で区切って 1 つのファイルにまとめる。スクリプトが分割して置く)
  wg_links_config = templatefile("${path.module}/templates/wg-links.conf.tpl", {
    links     = local.gateway_links
    mtu       = var.wireguard_mtu
    keepalive = var.wireguard_persistent_keepalive
    # 静的経路の送信元アドレス(IONOS 発の通信の送信元を、専用リンクの主アドレスでなく、wg0 のアドレスに固定する)
    local_src = split("/", var.wireguard_address)[0]
  })

  frr_config = templatefile("${path.module}/templates/frr.conf.tpl", {
    hostname                 = var.hostname
    ionos_asn                = var.ionos_asn
    bgp_router_id            = var.bgp_router_id
    gateway_bgp_peers        = local.gateway_bgp_peers
    local_src                = split("/", var.wireguard_address)[0]
    local_prefs              = sort(distinct([for p in local.gateway_bgp_peers : tostring(p.local_pref) if p.local_pref > 0]))
    wireguard_interface      = var.wireguard_interface
    inuyama_prefix_list      = join("\n", local.inuyama_prefix_list_rules)
    ionos_prefix_list        = join("\n", local.ionos_prefix_list_rules)
    soichiro_prefix_list     = var.soichiro_wireguard_public_key != "" ? join("\n", local.soichiro_prefix_list_rules) : ""
    ionos_network_statements = join("\n", local.ionos_network_statements)
  })

  haproxy_config = templatefile("${path.module}/templates/haproxy.cfg.tpl", {
    inuyama_ingress_vip        = var.inuyama_ingress_vip
    minecraft_backend_vip      = var.minecraft_backend_vip
    inuyama_ingress_port       = var.inuyama_ingress_port
    inuyama_ingress_https_port = var.inuyama_ingress_https_port
  })

  # このスクリプト自体の内容をtriggersでハッシュ追跡できるよう、
  # provisioner内に直接書かず独立したlocalとして定義する
  # (直接書くと内容を変更してもtriggersが変化せず再適用されない)。
  setup_script = <<-SCRIPT
    #!/bin/bash
    set -eo pipefail
    export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    umask 077
    exec > >(tee -a /tmp/ionos-gateway-setup.log) 2>&1

    case "${var.wireguard_interface}" in
      ""|*[!a-zA-Z0-9._-]*)
        echo "wireguard_interface contains unsupported characters"
        exit 1
        ;;
    esac

    haproxy_enabled="${local.haproxy_enabled}"
    manage_firewall="${var.manage_firewall}"

    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    # `--no-upgrade`: すでに入っているパッケージは、新しい版があっても上げない。`apt-get install <名前>` は、既存のパッケージを
    # 最新に上げ、frr・haproxy の postinst が、サービスを再起動する(BGP・接続中の通信が切れる)。足りないものを入れるだけにする。
    apt-get install -y --no-upgrade ca-certificates frr haproxy iproute2 iptables prometheus-node-exporter ufw wireguard

    install -d -m 700 /etc/wireguard

    if [ ! -f /etc/wireguard/ionos_private.key ]; then
      wg genkey > /etc/wireguard/ionos_private.key
      wg pubkey < /etc/wireguard/ionos_private.key > /etc/wireguard/ionos_public.key
    fi

    chmod 600 /etc/wireguard/ionos_private.key
    ionos_private_key=$(cat /etc/wireguard/ionos_private.key)

    # 設定が変わったときだけ、wg0 を再起動する(再起動すると、wg0 に載っている全 peer(Soichiro・CI・etcd・HAProxy など)が、
    # 一瞬切れる。FRR や ufw だけの変更で、wg0 を巻き込まない)。
    sed "s|__IONOS_PRIVATE_KEY__|$ionos_private_key|g" /tmp/ionos-wg0.conf.tpl > /etc/wireguard/${var.wireguard_interface}.conf.new
    chmod 600 /etc/wireguard/${var.wireguard_interface}.conf.new
    # 設定を置いてから反映するまでに、後ろの手順が失敗しても、次の実行で反映が飛ばされないよう、保留のマーカーを残す。
    # [Interface] の部分(Address・ListenPort・MTU・PrivateKey など)が同じで、[Peer] だけが変わったときは、再起動せず、
    # `wg syncconf`(systemctl reload)で差分だけを適用する(peer の追加・鍵の更新で、他の peer のセッションを切らない)。
    # [Interface] が変わったときは、従来どおり再起動する。
    wg_conf=/etc/wireguard/${var.wireguard_interface}.conf
    if ! cmp -s "$wg_conf.new" "$wg_conf"; then
      awk '/^\[Peer\]/ { exit } { print }' "$wg_conf.new" > "$wg_conf.new.iface"
      awk '/^\[Peer\]/ { exit } { print }' "$wg_conf" > "$wg_conf.old.iface" 2> /dev/null || true
      if [ -s "$wg_conf.old.iface" ] && cmp -s "$wg_conf.new.iface" "$wg_conf.old.iface"; then
        touch /etc/wireguard/.${var.wireguard_interface}-reload-pending
      else
        touch /etc/wireguard/.${var.wireguard_interface}-restart-pending
      fi
      rm -f "$wg_conf.new.iface" "$wg_conf.old.iface"
    fi
    mv -f "$wg_conf.new" "$wg_conf"

    # ゲートウェイごとの専用リンク(wg-gw*。kigawa-net/infra#238)。鍵は wg0 と同じ(ionos_private.key)。
    # 各リンクは独立したインターフェースなので、wg0 には触れない。設定が変わったとき、または起動していないときだけ、再起動する。
    if [ -s /tmp/ionos-wg-links.conf ]; then
      rm -rf /tmp/ionos-wg-links.d
      mkdir -m 700 /tmp/ionos-wg-links.d
      awk -v d=/tmp/ionos-wg-links.d '/^#### / { f = d "/" $2 ".conf"; next } f != "" { print > f }' /tmp/ionos-wg-links.conf
      for f in /tmp/ionos-wg-links.d/*.conf; do
        [ -e "$f" ] || continue
        link=$(basename "$f" .conf)
        case "$link" in
          wg-gw*[!a-z0-9]*|wg-gw)
            echo "unsupported link name: $link"
            exit 1
            ;;
          wg-gw*) ;;
          *)
            echo "unsupported link name: $link"
            exit 1
            ;;
        esac
        sed "s|__IONOS_PRIVATE_KEY__|$ionos_private_key|g" "$f" > "/etc/wireguard/$link.conf.new"
        chmod 600 "/etc/wireguard/$link.conf.new"
        link_changed=0
        if ! cmp -s "/etc/wireguard/$link.conf.new" "/etc/wireguard/$link.conf"; then
          link_changed=1
        fi
        mv -f "/etc/wireguard/$link.conf.new" "/etc/wireguard/$link.conf"
        systemctl enable "wg-quick@$link"
        if [ "$link_changed" = 1 ] || ! systemctl is-active --quiet "wg-quick@$link"; then
          systemctl restart "wg-quick@$link"
        fi
      done
      rm -rf /tmp/ionos-wg-links.d
    fi

    cat > /etc/sysctl.d/99-ionos-gateway.conf <<SYSCTL
    net.ipv4.ip_forward = 1
    SYSCTL
    sysctl --system

    install -d -m 755 /etc/systemd/system/frr.service.d
    cat > /etc/systemd/system/frr.service.d/ionos-gateway.conf <<UNIT
    [Unit]
    After=network-online.target wg-quick@${var.wireguard_interface}.service
    Wants=network-online.target wg-quick@${var.wireguard_interface}.service
    UNIT

    install -d -m 755 /etc/systemd/system/haproxy.service.d
    cat > /etc/systemd/system/haproxy.service.d/ionos-gateway.conf <<UNIT
    [Unit]
    After=network-online.target wg-quick@${var.wireguard_interface}.service
    Wants=network-online.target wg-quick@${var.wireguard_interface}.service
    UNIT

    systemctl daemon-reload
    systemctl enable wg-quick@${var.wireguard_interface}
    if [ -e /etc/wireguard/.${var.wireguard_interface}-restart-pending ] || ! systemctl is-active --quiet wg-quick@${var.wireguard_interface}; then
      systemctl restart wg-quick@${var.wireguard_interface}
      rm -f /etc/wireguard/.${var.wireguard_interface}-restart-pending /etc/wireguard/.${var.wireguard_interface}-reload-pending
    elif [ -e /etc/wireguard/.${var.wireguard_interface}-reload-pending ]; then
      # peer だけの変更: 差分だけ適用する(他の peer のセッションは切れない)。失敗したら、従来どおり再起動する
      if systemctl reload wg-quick@${var.wireguard_interface}; then
        echo "wg0: peer の変更を、wg syncconf で適用しました(再起動していません)"
      else
        echo "wg0: reload に失敗したので、再起動します"
        systemctl restart wg-quick@${var.wireguard_interface}
      fi
      rm -f /etc/wireguard/.${var.wireguard_interface}-reload-pending
    fi

    # FRR: 設定が変わらず、動いているときは何もしない。変わったときは、まず再読み込み(frr-reload.py。差分だけを適用し、
    # 既存の BGP セッションを切らない)を試し、失敗したときだけ、従来どおり再起動する(どちらも、最終的な設定は同じ)。
    frr_conf_changed=1
    if cmp -s /tmp/ionos-frr.conf /etc/frr/frr.conf; then
      frr_conf_changed=0
    fi
    install -m 640 -o frr -g frr /tmp/ionos-frr.conf /etc/frr/frr.conf
    sed -i 's/^zebra=.*/zebra=yes/' /etc/frr/daemons
    sed -i 's/^bgpd=.*/bgpd=yes/' /etc/frr/daemons
    systemctl enable frr
    if ! systemctl is-active --quiet frr; then
      systemctl restart frr
    elif [ "$frr_conf_changed" = 1 ]; then
      if ! systemctl reload frr; then
        echo "frr reload failed; restarting frr"
        systemctl restart frr
      fi
    fi

    # HAProxy: 設定が変わったとき、または動いていないときだけ、再起動する(再起動すると、接続中の Minecraft などが切れる)
    haproxy_conf_changed=1
    if cmp -s /tmp/ionos-haproxy.cfg /etc/haproxy/haproxy.cfg; then
      haproxy_conf_changed=0
    fi
    install -m 644 /tmp/ionos-haproxy.cfg /etc/haproxy/haproxy.cfg
    if [ "$haproxy_enabled" = "true" ]; then
      haproxy -c -f /etc/haproxy/haproxy.cfg
      systemctl enable haproxy
      if [ "$haproxy_conf_changed" = 1 ] || ! systemctl is-active --quiet haproxy; then
        systemctl restart haproxy
      fi
    else
      systemctl disable --now haproxy || true
    fi

    if [ "$manage_firewall" = "true" ]; then
      ufw allow ${var.firewall_ssh_port}/tcp
      ufw allow 80/tcp
      ufw allow 443/tcp
      ufw allow 25565/tcp
      ufw allow ${var.wireguard_listen_port}/udp
      # ゲートウェイごとの専用リンク(wg-gw*)の待ち受けポート
      %{for l in local.gateway_links~}
      ufw allow ${l.listen_port}/udp
      %{endfor~}
      # eBGPゲートウェイ(inuyama/k8s4、および冗長化用のk8s2)からの
      # BGP(179)・node-exporter(9100)接続を許可する。k8s2用のルールが
      # 無いと、k8s2からのBGP接続(TCP SYN)がUFWのdefault-denyで
      # 暗黙にドロップされ、external0セッションがIdleのまま進まない
      # 問題が起きる。
      %{for peer in local.gateway_bgp_peers~}
      # `insert 1`: すでに provisioning 済みの host では、あとから足す allow が、下の `ufw deny 179/tcp` の後ろに付いて効かない
      # (k8s2 起点の BGP の接続が、拒否される)。先頭に入れる(同じルールが既にあれば、何もしない)。
      ufw insert 1 allow in on ${peer.interface} from ${peer.wg_address} to any port 179 proto tcp
      ufw insert 1 allow in on ${peer.interface} from ${peer.wg_address} to any port 9100 proto tcp
      %{endfor~}
      # UFWのデフォルトforward(routed)ポリシーはDROPのため、ip_forward=1と
      # BGP/ルーティングが正しくてもWireGuardピア間の中継(soichiro/CI runner等の
      # クライアントからk8s4(inuyama)経由でクラスタLANへの通信)がずっと
      # 暗黙にブロックされていた。wg0インターフェース間の転送を明示的に許可する。
      ufw route allow in on ${var.wireguard_interface} out on ${var.wireguard_interface}
      # wg0 ↔ ゲートウェイごとの専用リンク(wg-gw*)の転送。stage 3 で経路をリンクに切り替えるとき、routed の既定(DROP)で
      # 落ちないよう、先に許可しておく(通信が無い間は、何も起きない)。
      %{for l in local.gateway_links~}
      ufw route allow in on ${var.wireguard_interface} out on ${l.name}
      ufw route allow in on ${l.name} out on ${var.wireguard_interface}
      %{endfor~}
      # Karmada の etcd #3(2379/2380)。下の `deny 2379:2380/tcp`(公開インターネット向け)より前に、
      # WireGuard 内の特定の送信元だけを許可する。ufw は順序で評価するため、`insert 1` で先頭に入れる
      # (すでに同じルールがあれば、スキップされる)。
      %{for src in var.etcd_allowed_sources~}
      ufw insert 1 allow in on ${var.wireguard_interface} from ${src} to any port 2379,2380 proto tcp
      %{endfor~}
      ufw deny 179/tcp
      ufw deny 6443/tcp
      ufw deny 2379:2380/tcp
      ufw deny 10250/tcp
      ufw --force enable
    fi

    systemctl enable prometheus-node-exporter
    systemctl restart prometheus-node-exporter

    wg show ${var.wireguard_interface}
    vtysh -c 'show bgp summary' || true
  SCRIPT
}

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

data "external" "inuyama_wireguard_public_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.inuyama_wireguard_public_key_bitwarden_id}") || exit 1
    # 2026-10-03: bwsが空を返すと「PublicKey =」が空のwg0.confが生成され、wg-quick@wg0が
    # 起動できずionosゲートウェイが約1.5時間停止した。空/null/異常な値は必ずエラーにして
    # applyを止める(WireGuard公開鍵は44文字のbase64)。
    if [ -z "$value" ] || [ "$value" = "null" ] || ! printf '%s' "$value" | grep -Eq '^[A-Za-z0-9+/]{43}=$'; then
      echo "inuyama_wireguard_public_key is empty or not a WireGuard public key" >&2
      exit 1
    fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

locals {
  ionos_secret_dir          = "/dev/shm/ionos-gateway-secrets"
  ionos_secret_stage_script = file("${path.module}/../../lib/secret-stage.sh")
}

resource "null_resource" "ionos_gateway" {
  lifecycle {
    # ゲートウェイごとの専用リンクの name・listen_port・アドレスが、重複していないこと(var.gateway_links と inuyama_gateway_link の合成後)
    precondition {
      condition = (
        length(distinct([for l in local.gateway_links : l.name])) == length(local.gateway_links) &&
        length(distinct([for l in local.gateway_links : l.listen_port])) == length(local.gateway_links) &&
        # アドレスは、文字列ではなく、/30 のネットワーク(正規化)で比べる(同じ /30 の別アドレスを、重複として拒否する)
        length(distinct([for l in local.gateway_links : cidrhost(l.address, 0)])) == length(local.gateway_links) &&
        length(distinct([for l in local.gateway_links : l.peer_address])) == length(local.gateway_links)
      )
      error_message = "gateway_links(inuyama_gateway_link を含む)の name・listen_port・/30 のネットワーク・peer_address が重複しています。"
    }

    # local-preference の順序: 専用リンクは、wg0 経由(wg0_inuyama_local_pref)より大きく、k8s4 のリンク(inuyama_gateway_link)は、
    # 他の専用リンク(k8s2 など)より大きいこと。逆になると、切り替え後に、wg0 経由の古い経路や、予備の経路が、主になる。
    precondition {
      condition = (
        alltrue([for l in local.gateway_links : l.local_pref > var.wg0_inuyama_local_pref && l.local_pref == floor(l.local_pref) && l.local_pref <= 4000000000]) &&
        (var.inuyama_gateway_link == null || alltrue([for l in var.gateway_links : var.inuyama_gateway_link.local_pref > l.local_pref]))
      )
      error_message = "local-preference は、専用リンク(gateway_links の local_pref)が wg0_inuyama_local_pref より大きい整数で、k8s4 のリンク(inuyama_gateway_link)が他のリンクより大きくなければなりません。"
    }
  }

  triggers = {
    setup_version                  = "3"
    host                           = var.host
    inuyama_wireguard_publickey_id = var.inuyama_wireguard_public_key_bitwarden_id
    inuyama_wireguard_publickey    = sha256(data.external.inuyama_wireguard_public_key.result.value)
    wireguard_config               = sha256(local.wireguard_config)
    wireguard_links                = sha256(local.wg_links_config)
    k8s1_wireguard_public_key      = sha256(var.k8s1_wireguard_public_key)
    k8s2_wireguard_public_key      = sha256(var.k8s2_wireguard_public_key)
    frr_config                     = sha256(local.frr_config)
    haproxy_config                 = sha256(local.haproxy_config)
    setup_script                   = sha256(local.setup_script)
    firewall                       = tostring(var.manage_firewall)
    haproxy_enabled                = tostring(local.haproxy_enabled)
  }

  connection {
    type        = "ssh"
    host        = var.host
    user        = var.ssh_user
    private_key = data.external.ssh_key.result.value
  }

  provisioner "file" {
    content     = local.ionos_secret_stage_script
    destination = "/tmp/ionos-secret-stage.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "SECRET_STAGE_DIR=${local.ionos_secret_dir} bash /tmp/ionos-secret-stage.sh prepare sudo-pass",
    ]
  }

  provisioner "file" {
    content     = data.external.sudo_password.result.value
    destination = "${local.ionos_secret_dir}/sudo-pass"
  }

  provisioner "file" {
    content     = local.wireguard_config
    destination = "/tmp/ionos-wg0.conf.tpl"
  }

  provisioner "file" {
    content     = local.wg_links_config
    destination = "/tmp/ionos-wg-links.conf"
  }

  provisioner "file" {
    content     = local.frr_config
    destination = "/tmp/ionos-frr.conf"
  }

  provisioner "file" {
    content     = local.haproxy_config
    destination = "/tmp/ionos-haproxy.cfg"
  }

  provisioner "file" {
    content     = local.setup_script
    destination = "/tmp/ionos-gateway-setup.sh"
  }

  provisioner "remote-exec" {
    inline = [
      "if [ \"$(id -u)\" -eq 0 ]; then bash /tmp/ionos-gateway-setup.sh; rc=$?; SECRET_STAGE_DIR=${local.ionos_secret_dir} bash /tmp/ionos-secret-stage.sh clean; else sudo -S env SECRET_STAGE_DIR=${local.ionos_secret_dir} bash /tmp/ionos-secret-stage.sh run -- bash /tmp/ionos-gateway-setup.sh < ${local.ionos_secret_dir}/sudo-pass; rc=$?; fi; rm -f /tmp/ionos-gateway-setup.sh /tmp/ionos-wg0.conf.tpl /tmp/ionos-wg-links.conf /tmp/ionos-frr.conf /tmp/ionos-haproxy.cfg /tmp/ionos-secret-stage.sh; exit $rc",
    ]
  }
}

# Karmada の外部 etcd のメンバー(etcd #3)を、IaC で構成し、learner として参加させる(kigawa-net/kigawa-net-k8s#272)。
# 参加は learner まで。promote は、しない(quorum の理由は、モジュールの README を参照)。
# WireGuard のゲートウェイ(wg0 と経路)が整ってから実行する。
module "karmada_etcd_member" {
  source = "../modules/karmada-etcd-member"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value

  # IONOS を learner として参加させる。前提: クラスターの learner が 0 であること(etcd 3.6 の --max-learners の既定は 1。
  # Soichiro を先に promote しておく)。learner が残っていると、member add が失敗する(登録は、されない)。
  # promote は、この module では行わない(IONOS が追いついてから、手動で。kigawa-net-k8s#272 の手順)。
  join = true

  depends_on = [null_resource.ionos_gateway]
}

# Karmada の control plane(CP #3)を、IaC で構成する(kigawa-net/kigawa-net-k8s#268)。
# stage = "prepare" の間は、バイナリ・ユニット・slice・/etc/hosts・REDIRECT・ufw(5443)を用意するだけで、**Karmada のサービスは、何も起動しない**。
# apiserver / full に上げるには、証明書と鍵(/etc/karmada/pki/)を、この IaC の外で用意してから、別の PR で stage を変える。
# etcd #3 が、3 メンバーの voter になってから実行する(kube-apiserver は、etcd の 3 メンバーに接続する)。
module "karmada_cp_member" {
  source = "../modules/karmada-cp-member"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value

  # full: kube-apiserver のあと、webhook → aggregated-apiserver → metrics-adapter → scheduler → controller-manager の順に、
  # 1 つずつ起動して確認する(kube-controller-manager は、CA の鍵を置かないため、動かさない)。
  # 証明書と鍵(karmada.key を含む)は、この IaC の外で配置済みであること。揃っていなければ、起動せずに中止する。
  # 1 つでも起動に失敗したら、CP のサービスをすべて止める。戻すときは stage を "apiserver" / "prepare" にする。
  stage = "full"

  # メンバークラスタ(inuyama)の apiEndpoint(https://k8s.kigawa.net:6443)は、IONOS では公開 IP(IONOS 自身)に解決され、
  # 6443 を待ち受けていないため拒否される。クラスターの VIP(kube-vip)に向ける(kigawa-net/infra#281)。
  extra_hosts = {
    "k8s.kigawa.net" = "10.0.0.100"
  }

  depends_on = [module.karmada_etcd_member]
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

# 公開ノードとして、他のノードからの接続(11010 の tcp/udp)を受ける。WireGuard・FRR・BGP には触れない。
module "easytier" {
  source     = "../modules/easytier"
  count      = var.easytier_enabled ? 1 : 0
  depends_on = [null_resource.ionos_gateway]

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  easytier_version    = var.easytier_version
  easytier_sha256     = var.easytier_sha256
  secure_mode_enabled = var.easytier_secure_mode_enabled
  network_name        = var.easytier_network_name
  network_secret      = data.external.easytier_network_secret[0].result.value
  overlay_address     = var.easytier_overlay_address
  peers               = var.easytier_peers
  ufw_allow           = ["11010/tcp", "11010/udp"]

  # Overlay からの受信は、許可リスト(既定は空)だけに絞る(設計書 §7、kigawa-net/infra#368)
  overlay_firewall = true
  overlay_allow    = var.easytier_overlay_allow
}

# OpenBao のバックアップ(modules/openbao-backup)。openbao_backup_enabled=false のときは、bws にも触れず、何も作らない。
# 値は bws から読む(空や null なら止める)。ID が空の任意のもの(死活監視の URL)だけは、空のままでよい。
data "external" "openbao_backup_b2_key_id" {
  count = var.openbao_backup_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.openbao_backup_b2_key_id_bitwarden_id}" ]; then echo "openbao_backup_b2_key_id_bitwarden_id が未設定" >&2; exit 1; fi
    value=$(bws_get_value "${var.openbao_backup_b2_key_id_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "openbao_backup_b2_key_id: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "openbao_backup_b2_secret" {
  count = var.openbao_backup_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.openbao_backup_b2_secret_bitwarden_id}" ]; then echo "openbao_backup_b2_secret_bitwarden_id が未設定" >&2; exit 1; fi
    value=$(bws_get_value "${var.openbao_backup_b2_secret_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "openbao_backup_b2_secret: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "openbao_backup_approle_role_id" {
  count = var.openbao_backup_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.openbao_backup_approle_role_id_bitwarden_id}" ]; then echo "openbao_backup_approle_role_id_bitwarden_id が未設定" >&2; exit 1; fi
    value=$(bws_get_value "${var.openbao_backup_approle_role_id_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "openbao_backup_approle_role_id: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "openbao_backup_approle_secret_id" {
  count = var.openbao_backup_enabled ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    if [ -z "${var.openbao_backup_approle_secret_id_bitwarden_id}" ]; then echo "openbao_backup_approle_secret_id_bitwarden_id が未設定" >&2; exit 1; fi
    value=$(bws_get_value "${var.openbao_backup_approle_secret_id_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "openbao_backup_approle_secret_id: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

data "external" "openbao_backup_healthcheck_url" {
  count = var.openbao_backup_enabled && var.openbao_backup_healthcheck_url_bitwarden_id != "" ? 1 : 0

  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.openbao_backup_healthcheck_url_bitwarden_id}") || exit 1
    if [ -z "$value" ] || [ "$value" = "null" ]; then echo "openbao_backup_healthcheck_url: bws secret is empty" >&2; exit 1; fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

module "openbao_backup" {
  source = "../modules/openbao-backup"
  count  = var.openbao_backup_enabled ? 1 : 0

  # overlay(EasyTier)経由で bao ノードに届く。easytier が入ってから動かす
  depends_on = [module.easytier]

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  enabled              = true
  b2_endpoint          = var.openbao_backup_b2_endpoint
  b2_region            = var.openbao_backup_b2_region
  b2_bucket            = var.openbao_backup_b2_bucket
  b2_access_key_id     = try(data.external.openbao_backup_b2_key_id[0].result.value, "")
  b2_secret_access_key = try(data.external.openbao_backup_b2_secret[0].result.value, "")
  age_recipient        = var.openbao_backup_age_recipient
  bao_endpoints        = var.openbao_backup_bao_endpoints
  approle_role_id      = try(data.external.openbao_backup_approle_role_id[0].result.value, "")
  approle_secret_id    = try(data.external.openbao_backup_approle_secret_id[0].result.value, "")
  object_lock_mode     = var.openbao_backup_object_lock_mode
  healthcheck_url      = try(data.external.openbao_backup_healthcheck_url[0].result.value, "")
  hosts_entries        = var.openbao_backup_hosts_entries
}
