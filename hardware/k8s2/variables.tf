variable "host" {
  type    = string
  default = "192.168.1.20"
}

variable "server_ip" {
  type    = string
  default = "10.0.0.120"
}

variable "ssh_user" {
  type    = string
  default = "kigawa"
}

variable "k8s_endpoint" {
  type    = string
  default = "k8s.kigawa.net"
}

variable "k8s_version" {
  description = "Kubernetes minor version (e.g. 1.30)"
  type        = string
  default     = "1.30"
}

variable "control_plane_host" {
  type    = string
  default = "k8s4"
}

variable "control_plane_ssh_user" {
  type    = string
  default = "kigawa"
}

variable "remove_dead_control_plane_ips" {
  description = "etcdから削除する死んだcontrol-planeのIPリスト (スペース区切り)"
  type        = string
  default     = ""
}

variable "ssh_key_bitwarden_id" {
  type    = string
  default = "0393671f-6ef0-4650-be98-b364013f8644"
}

variable "sudo_password_bitwarden_id" {
  type    = string
  default = "52b44d60-7cab-429f-929a-b4340139b6d8"
}

variable "bgp_local_as" {
  description = "Inuyama K8s (ローカル) の AS 番号"
  type        = number
  default     = 65000
}

variable "bgp_peers" {
  description = "iBGPピアのIPリスト"
  type        = list(string)
  default     = ["10.0.0.103", "10.0.0.140"]
}

variable "kube_vip_address" {
  description = "コントロールプレーンVIPのIPアドレス"
  type        = string
  default     = "10.0.0.100"
}

variable "kube_vip_interface" {
  type    = string
  default = "enp0s31f6"
}

variable "ionos_return_gateway" {
  description = <<-DESC
    LAN(10.0.0.0/24)発で IONOS(172.31.254.2)および WireGuard ピア全体(172.31.254.0/24。CI ランナー等)宛の通信の、next-hop(k8s4 の LAN アドレス)。
    k8s2 は IONOS と専用の wg1(172.31.254.12/32)を持ち、172.31.254.2/32 を wg1 に向けている(eBGP の到達性のため)。
    その結果、LAN 経由で来た要求(IONOS → 10.0.0.120 / VIP)への返信も、送信元 10.0.0.x のまま wg1 で IONOS に返り、
    IONOS の wg0(k8s2 の peer の AllowedIPs は 172.31.254.12/32 のみ)で破棄される。送信元が LAN のときだけ、k8s4 経由で返す。
    IONOS が 10.0.0.0/24 宛に使う peer(k8s4)と同じ経路になるため、往復が揃う。k8s2 が kube-vip の VIP を保持したときの
    CI ランナー等からの API 通信の戻りも、この経路で届く(#672)。
  DESC
  type        = string
  default     = "10.0.0.140"
}

variable "kube_vip_api_server_ip" {
  description = "kube-vipがリーダー選出で参照するAPIサーバーIP (VIP喪失時の自己参照デッドロックを避けるため、kube_vip_addressとは別の到達可能なアドレスにすること)。127.0.0.1(自ノードのローカルAPIサーバー)を指定し、外部LB(旧: host1のhaproxy VM)への単一障害点依存を避ける"
  type        = string
  default     = "127.0.0.1"
}

variable "kube_vip_health_peers" {
  description = "kube-vip のヘルス連動で、止める前に確認する、他の control-plane の apiserver (k8s1 / k8s4 の server_ip)。健全なものが 1 つも無ければ止めない (issue #232)"
  type        = list(string)
  default     = ["10.0.0.103", "10.0.0.140"]
}

variable "etcd_backup_enabled" {
  description = "etcd の定期スナップショット(R2 へ、age で暗号化)を有効にする (issue #189)。age の公開鍵と R2 の認証情報が揃うまでは false"
  type        = bool
  default     = true
}

variable "etcd_backup_age_recipient" {
  description = "スナップショットを暗号化する age の公開鍵(age1...)。秘密鍵は、ノードに置かず、Bitwarden に保管する(公開鍵は秘密ではない)"
  type        = string
  default     = "age1n5ccnfwjrmd24vruuj4jjlag3lzdglqqv3u8ve3xa0mlqxqhrewsdfwf7a"
}

variable "etcd_backup_r2_access_key_bitwarden_id" {
  description = "etcd-backup バケット限定の R2 アクセスキー ID の Bitwarden Secrets の UUID(etcd-backup-r2-access-key-id)。UUID は秘密ではない。空のときは、Bitwarden に触れない"
  type        = string
  default     = "dcb5a742-001d-4b04-9581-b4dd00263c30"
}

variable "etcd_backup_r2_secret_bitwarden_id" {
  description = "etcd-backup バケット限定の R2 シークレットアクセスキーの Bitwarden Secrets の UUID(etcd-backup-r2-secret-access-key)"
  type        = string
  default     = "c4779430-503a-4cc0-b4fd-b4dd00263d66"
}

variable "dns_vip" {
  description = "DNS VIPのIPアドレス (全control-planeノードからBGP広告)"
  type        = string
  default     = "10.0.0.53"
}

variable "gateway_vip" {
  description = "デフォルトゲートウェイの仮想IPアドレス"
  type        = string
  default     = "10.0.0.254"
}

variable "core_router_vip" {
  description = "Core Router VIP (#241)。LAN(192.168.1.0/24)側の仮想コアルーターの next-hop。prefix 付き"
  type        = string
  default     = "192.168.1.200/24"
}

variable "wireguard_address" {
  description = "WireGuard インターフェースのアドレス"
  type        = string
  default     = "172.31.255.12/24"
}

variable "wireguard_server_public_key" {
  description = "Alice の WireGuard 公開鍵。aliceは廃止済みのため空にし、module.wireguard(count = ... != \"\" ? 1 : 0)を無効化してトンネル自体を破棄する"
  type        = string
  default     = ""
}

variable "wireguard_server_endpoint" {
  description = "Alice の WireGuard エンドポイント"
  type        = string
  default     = "161.248.62.66:51820"
}

variable "wireguard_server_allowed_ips" {
  description = "WireGuard トンネル経由でルーティングする IP レンジ"
  type        = list(string)
  default     = ["172.31.255.0/24"]
}

variable "wireguard_ionos_interface" {
  description = "Ionos hub 向け WireGuard インターフェース名"
  type        = string
  default     = "wg1"
}

variable "wireguard_ionos_address" {
  description = "Ionos hub 向け WireGuard インターフェースのアドレス。/24ではなく/32にすることで、172.31.254.0/24宛のkernel-connected経路が自動生成されるのを防ぐ(ionos以外の宛先はBGP経由(k8s4/inuyama)で正しくルーティングされるべきだが、/24だとこのkernel経路がBGP経路より優先されてしまい、ionosの暗号ルーティング(AllowedIPs)チェックで送信元不一致により無言破棄されていた)"
  type        = string
  default     = "172.31.254.12/32"
}

variable "wireguard_ionos_server_public_key" {
  description = "Ionos の WireGuard 公開鍵 (cat /etc/wireguard/ionos_public.key で取得)"
  type        = string
  default     = "OH5QiXaMfpmH8nHVU1Onnfom4BZcq4zx5Ux6R6R4LR0="
}

variable "wireguard_ionos_server_endpoint" {
  description = "Ionos の WireGuard エンドポイント"
  type        = string
  default     = "74.208.55.86:51820"
}

variable "wireguard_ionos_server_allowed_ips" {
  description = "WireGuard トンネル経由でルーティングする IP レンジ (Ionos hub)。k8s2はk8s4(inuyama)の冗長化として2本目のeBGPゲートウェイを兼ねるため、ionos自身の/32だけでなく172.31.254.0/24全体を含める(k8s4のionos_wireguard_allowed_ipsと同じ理由: soichiro等の他ピア宛トラフィックをこのトンネル経由で中継できるようにする)"
  type        = list(string)
  default     = ["172.31.254.0/24"]
}

# --- IONOS との専用リンク(kigawa-net/infra#238) ---------------------------------------------------
# wg1(上)は IONOS の wg0 に載っていて、IONOS 側の k8s2 の peer の AllowedIPs は 172.31.254.12/32 だけ。そのため、送信元が 10.0.0.x の
# パケットを IONOS が破棄する。専用のリンク(peer は 1 つ、AllowedIPs = 0.0.0.0/0)なら、この制約がない。
# 鍵は新しく作らない(wg1 と同じ /etc/wireguard/privatekey を使う。IONOS 側の peer の公開鍵も、そのまま使える)。
variable "ionos_link_interface" {
  description = "IONOS との専用リンクのインターフェース名"
  type        = string
  default     = "wg-ionos"
}

variable "ionos_link_address" {
  description = "IONOS との専用リンクの、k8s2 側のアドレス(172.31.252.4/30 の .6)"
  type        = string
  default     = "172.31.252.6/30"
}

variable "ionos_link_peer_address" {
  description = "IONOS との専用リンクの、IONOS 側のアドレス(BGP の neighbor)"
  type        = string
  default     = "172.31.252.5"
}

variable "ionos_link_import_enabled" {
  description = <<-DESC
    k8s2 の IONOS との専用リンク(wg-ionos)の eBGP から、IONOS の経路(172.31.254.0/24 と Soichiro の管理 IP)を取り込むか。
    true: k8s4 の専用リンクが落ちたときの、Inuyama → IONOS の戻りのフォールバックになる(k8s4 は local-preference 200、こちらは 100)。
    false: 何も取り込まない(切り替え前の状態)。**元に戻すときは false にして apply**(FRR は reload)。
  DESC
  type        = bool
  default     = true
}

variable "ionos_link_endpoint" {
  description = "IONOS の、このリンク専用の待ち受けポート(hardware/ionos の gateway_links の listen_port と同じ)"
  type        = string
  default     = "74.208.55.86:51822"
}

variable "ionos_bgp_as" {
  description = "ionosのAS番号(eBGP用)"
  type        = number
  default     = 65030
}

variable "inuyama_asn" {
  description = "k8s2がionosとのeBGPで名乗るAS番号。k8s4(inuyama)の冗長ゲートウェイとして同じASN(65010)を再利用する(同一顧客ASからの複数eBGPセッションはマルチホーミングの一般的な構成)"
  type        = number
  default     = 65010
}

variable "maas_rack_enabled" {
  description = "true にすると、この host(k8s2)に MAAS の Rack コントローラーを導入する(kigawa-net/infra#207、docs/maas-design.md。DHCP の primary の予定)。DHCP は有効にしない(別の段階)。**戻すときは、host の /var/lib/maas-rack-module/maas-rack-rollback.sh を root で実行してから false にする**(false にするだけでは、パッケージは消えない)"
  type        = bool
  default     = true
}

variable "maas_rack_version" {
  description = "この host(k8s2)の MAAS の Rack のバージョン(major.minor)。DHCP の primary。k8s4 を 3.7.4 に上げて、rackd / agent が active であることを確認したので、3.7 にそろえる(kigawa-net/infra#317)。Rack は Region(kigawa-net-k8s の maas/region.yaml。いま 3.7)より新しくできない。更新と、3.7.4 の Rack だけの構成の不具合の回避は、modules/maas-rack/files/maas-rack-upgrade.sh と maas-rack-shim.sh が行う"
  type        = string
  default     = "3.7"
}

variable "maas_secret_bitwarden_id" {
  description = "MAAS の共有 secret(Region の /var/lib/maas/secret と同じ、32 桁の 16 進数)の Bitwarden の ID(項目名 maas-rack-shared-secret。値ではなく ID)。kigawa-net-k8s の maas-secret(88 文字。MAAS の secret ではない)とは別物。maas_rack_enabled が true のときだけ使う"
  type        = string
  default     = "a7ce1226-55cd-4565-9b61-b4ea00f130f0"
}

variable "maas_rack_lan_address" {
  description = "このホスト(k8s2)の、LAN(192.168.1.0/24)側のアドレス。Rack のポート(TFTP・proxy・NTP・HTTP・syslog)は、この宛先への LAN からの接続だけを許可し、それ以外(VIP 宛て、クラスタのサービス IP 宛て)は DROP する。server_ip(クラスタの LAN のアドレス)とは別"
  type        = string
  default     = "192.168.1.20"
}

variable "maas_rack_dhcp_peer_address" {
  description = "DHCP の failover の相手(もう一方の Rack)の、LAN 側のアドレス。k8s2 の相手は 192.168.1.120。Rack のファイアウォールで、このアドレスから、failover のポート(tcp 647 / 7911)への接続だけを許可する"
  type        = string
  default     = "192.168.1.120"
}

# EasyTier(kigawa-net/infra#390、docs/network-vpn-architecture-design.md §4.1)。
# false のときは、何も作らず、Bitwarden にも触れない(plan は no-op)。有効化は 1 台ずつ、別の PR で行う。
variable "easytier_enabled" {
  description = "true のときだけ EasyTier を入れる(NAT 配下のノードとして、公開 Peer 2 台へ接続する)。有効化: 2026-10-29(control-plane では k8s4 の次。k8s1 は確認後)"
  type        = bool
  default     = true
}

variable "easytier_secure_mode_enabled" {
  description = "EasyTier Secure Mode を有効にする。**混在できない**(secure と非 secure は、どちらの向きでも接続できず、オーバーレイが分断される。#503 の障害)。有効にする前に、docs/easytier-secure-mode-rollout.md を読むこと"
  # 手元の実験で確認済み(hardware/modules/easytier/experiment-secure-mode.sh): 1 台ずつ切り替えると、混在で分断される。
  # 全ノードを同時に切り替えるか、ハブ(network_secret)とエッジ(credential)の設計にする。credential は、ノード間の接続には不要。
  type    = bool
  default = false
}

variable "easytier_network_secret_bitwarden_id" {
  description = "EasyTier のネットワーク Secret の bws の ID(easytier-network-secret)。ionos・bao-02・bao-03 と同じ値"
  type        = string
  default     = "698da56c-a169-4837-93a1-b4f00107b513"
}

variable "easytier_credential_secret_bitwarden_id" {
  description = "credential 認証のエッジが使う秘密鍵の bws の ID(easytier-credential-<ノード名>)。空なら credential を使わない。secure_mode_enabled = true と併せて設定する"
  type        = string
  default     = ""
}

variable "easytier_network_name" {
  type    = string
  default = "kigawa-net"
}

variable "easytier_version" {
  description = "採用バージョン(docs/network-vpn-architecture-design.md §4.1)。GitHub の latest(prerelease でない最新)"
  type        = string
  default     = "2.6.4"
}

variable "easytier_sha256" {
  description = "easytier-linux-x86_64-v2.6.4.zip の SHA-256(自分でダウンロードして計算し、GitHub の digest とも一致を確認した値)。easytier_version を上げるときは、必ず更新する"
  type        = string
  default     = "61b659eaedba658fa66fe47d17e1426cdd77e5d02fa15fed447bb4357c09dfd6"
}

variable "easytier_overlay_address" {
  description = "このノードの EasyTier の Overlay アドレス(設計書 §4.1。k8s4 が Inuyama Gateway の 10.250.0.11)"
  type        = string
  default     = "10.250.0.13/24"
}

variable "easytier_peers" {
  description = "初期接続先の公開 Peer(ServerCheap = bao-02 と IONOS)。特定の 1 台だけに依存しない"
  type        = list(string)
  default     = ["tcp://207.231.111.196:11010", "tcp://74.208.55.86:11010"]
}

variable "easytier_overlay_allow" {
  description = "EasyTier の Overlay(10.250.0.0/24)からの受信を許可するポート。control-plane は ufw を使わないので、iptables で絞る(modules/overlay-firewall)。Overlay の他ノードから 6443・10250・etcd に届かないようにする(設計書 §7)。179/tcp は、bao-02/03 との eBGP(overlay 上の BGP セッション)用。FRR は設定した neighbor 以外の接続を受けない"
  type        = list(string)
  default     = ["179/tcp"]
}

variable "easytier_snat_source_cidr" {
  description = "LAN(Pod・node)から Overlay(tun0)へ出る通信を MASQUERADE する送信元。EasyTier は宛先が Overlay の IP のパケットしか peer へ送らないので、LAN の送信元(192.168.1.x)の応答は bao 側で捨てられる。ルーター(この node)の Overlay の IP に書き換えると、応答はこの node へ戻る。VIP を持つ node が変わっても動くよう、control-plane 3 台すべてに入れる(modules/overlay-firewall)。空なら入れない"
  type        = string
  default     = "192.168.1.0/24"
}

# GRE トンネル(FRR をトンネル上の BGP で動かすための土台。設計書 §7 の 1・2。既定は無効)。
variable "gre_overlay_enabled" {
  description = "true のとき、EasyTier の Overlay 上に、Overlay のアドレスを両端にした GRE トンネルを張る(modules/gre-overlay-tunnel)。既定は true(2026-11-04 に有効化。k8s2 のトンネルは gre-bao02・gre-bao03)。false にしても、次の apply でトンネルは消えないので、手動で止める(modules/gre-overlay-tunnel/README.md)。BGP の neighbor は、まだトンネルに切り替えない(設計書 §7 の 3)。control-plane 側は、相手(bao-02/03)からの gre を、overlay_firewall の overlay_allow で許可する。"
  type        = bool
  default     = true
}
