variable "enabled" {
  description = "false のときは、何も作らず、Bitwarden にも触れない。WireGuard と journald-limit は適用済み(2026-10-27)なので true。OpenBao は openbao_node_enabled で別に制御する"
  type        = bool
  default     = true
}

variable "openbao_node_enabled" {
  description = "true のときだけ OpenBao を入れる(enabled = true も必要)。false なら WireGuard・journald-limit・EasyTier・SSH 堅牢化だけを適用する(OpenBao は 2026-10-28 に導入済みなので true)。cloudflare_api_token_bitwarden_id・peers・openbao_deb_sha256 が揃ってから true にする"
  type        = bool
  default     = true
}

variable "apt_upgrade_time_utc" {
  description = "apt-daily-upgrade.timer の日次実行時刻(UTC)"
  type        = string
  default     = "09:00"

  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.apt_upgrade_time_utc))
    error_message = "apt_upgrade_time_utc は 24 時間制の HH:MM で指定する(例: 09:00)。"
  }
}

variable "host" {
  description = "bao-03 の SSH の接続先(別 VPS のグローバルアドレス)"
  type        = string
  default     = "143.203.220.195"
}

variable "ssh_user" {
  type    = string
  default = "root"
}

variable "ssh_key_bitwarden_id" {
  description = "bao-03 専用の SSH 秘密鍵の bws の ID(bao-03-ssh-private-key)"
  type        = string
  default     = "c10c4263-7cda-4e7d-b71c-b4f100118590"
}

variable "sudo_password_bitwarden_id" {
  description = "bao-03 の sudo パスワードの bws の ID(bao-03-sudo-password)"
  type        = string
  default     = "44521c59-a994-4363-b681-b4f10011863e"
}

variable "cloudflare_api_token_bitwarden_id" {
  description = "certbot の DNS-01 に使う Cloudflare の API トークンの bws の ID(bao-cloudflare-dns01-token)。**フォールバック用**: hardware/cloudflare の dns01_tokens (#700) が state にあればそちらが優先される。openbao_node_enabled = true のとき、state・bws のどちらも無いと apply できない"
  type        = string
  default     = "592c8dfd-1622-47cb-abb9-b4f00103c2a3"
}

variable "fqdn" {
  description = "bao-03 の証明書の名前。certbot が Let's Encrypt から DNS-01 で発行する。/etc/hosts で WireGuard の IP に向ける"
  type        = string
  default     = "bao-03.kigawa.net"

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.fqdn))
    error_message = "fqdn は小文字の FQDN(例: bao-03.kigawa.net)。"
  }
}

variable "acme_email" {
  description = "Let's Encrypt の連絡先メール。空なら --register-unsafely-without-email。実在のアドレスは既定値に書かない(tfvars で渡す)"
  type        = string
  default     = ""
}

variable "acme_staging" {
  description = "true なら Let's Encrypt の staging(試験用)を使う。切り替えると、既存の証明書を消して発行し直す"
  type        = bool
  default     = false
}

variable "node_id" {
  description = "raft の node_id"
  type        = string
  default     = "bao-03"
}

variable "wg_address" {
  description = "bao-03 の WireGuard 上の IPv4 アドレス(単独、CIDR なし)。hardware/ionos の bao03_wireguard_address と一致させる。/32 で wg0 に載せる"
  type        = string
  default     = "172.31.254.31"
}

variable "wireguard_server_public_key" {
  description = "IONOS hub(hardware/ionos)の WireGuard 公開鍵。cat /etc/wireguard/ionos_public.key で取得した値(公開情報)。空文字のままでは enabled = true にできない"
  type        = string
  default     = "OH5QiXaMfpmH8nHVU1Onnfom4BZcq4zx5Ux6R6R4LR0="
}

variable "wireguard_server_endpoint" {
  description = "IONOS hub の WireGuard エンドポイント(IP:port)。bao-03 から hub へ発信する(hub 側に endpoint は持たせない)"
  type        = string
  default     = "74.208.55.86:51820"
}

variable "wireguard_server_allowed_ips" {
  description = "hub 経由でルーティングする IP レンジ。raft の相手(他のスポーク)は 172.31.254.0/24、bao-01(K8s 上の StatefulSet)の LoadBalancer VIP は Inuyama の 10.0.0.0/24 にあるため、両方を hub に向ける。bao-03 は BGP を話さないので、静的に指定する。hub 側の bao-03 ピアは /32 だけなので、10.0.0.0/24 は k8s4 ピアの AllowedIPs と衝突しない(issue #121)"
  type        = list(string)
  default     = ["172.31.254.0/24", "10.0.0.0/24"]
}

variable "peers" {
  description = "他の bao ノード(retry_join 先と /etc/hosts)。fqdn は証明書の名前(例: bao-03.kigawa.net)、address は Raft のネットワークの IPv4(bao-02/03 は EasyTier のオーバーレイ、bao-01 は MetalLB の VIP)"
  type = list(object({
    fqdn    = string
    address = string
  }))
  default = [
    { fqdn = "bao-02.kigawa.net", address = "10.250.0.1" },
    # bao-01(K8s の StatefulSet。MetalLB の VIP 経由。10.0.0.0/24 は BGP/GRE か、暫定の wg0 経路で届く)
    { fqdn = "bao01.kigawa.net", address = "10.0.0.245" },
  ]

  validation {
    condition = alltrue([
      for p in var.peers :
      can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", p.fqdn)) &&
      can(regex("^(\\d{1,3}\\.){3}\\d{1,3}$", p.address))
    ])
    error_message = "peers の fqdn は小文字の FQDN、address は WireGuard の IPv4(単独)。"
  }
}

variable "openbao_version" {
  description = "固定する OpenBao のバージョン(X.Y.Z)。latest は使わない。2.7.2 は 2026-10-26 のセキュリティ修正リリース(GHSA 5 件)"
  type        = string
  default     = "2.7.2"
}

variable "openbao_deb_sha256" {
  description = "公式の .deb(openbao_2.7.2_linux_amd64.deb)の SHA256。リリースの checksums.txt と、ダウンロードした実物の sha256sum の両方で一致を確認した(2026-10-27)。openbao_version を上げるときは、必ず更新する"
  type        = string
  default     = "42bd0890a8e2060e5f29410ea828ee047aa2de21028045731a0516d5a532928c"
}

variable "wipe_data_on_failure" {
  description = "true のときだけ、失敗時に /var/lib/openbao を消す(初回構築の失敗からの復旧用)。既定 false"
  type        = bool
  default     = false
}

# EasyTier(kigawa-net/infra#350、docs/network-vpn-architecture-design.md §4.1)。
# false のときは、何も作らず、Bitwarden にも触れない(plan は no-op)。ネットワーク Secret を bws に登録してから true にする。
variable "easytier_enabled" {
  description = "true のときだけ EasyTier を入れる。easytier_network_secret_bitwarden_id が必要"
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
  description = "EasyTier のネットワーク Secret の bws の ID(easytier-network-secret、2026-10-28 登録)。ionos・bao-02・bao-03 で同じ値を使う"
  type        = string
  default     = "698da56c-a169-4837-93a1-b4f00107b513"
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
  description = "このノードの EasyTier の Overlay アドレス(設計書 §4.1)"
  type        = string
  default     = "10.250.0.31/24"
}

variable "easytier_peers" {
  description = "もう一方の公開ノードへの接続先(初期接続先)"
  type        = list(string)
  default     = ["tcp://74.208.55.86:11010", "tcp://207.231.111.196:11010"]
}

variable "easytier_overlay_allow" {
  description = "EasyTier の Overlay(10.250.0.0/24)からの受信を許可するポート。OpenBao の Raft(8200/8201)を Overlay(tun0)経由で通すため。179/tcp は、Inuyama の control-plane との eBGP(frr_overlay_enabled)用(host-hardening の extra_interfaces = [\"tun0\"])。Overlay の送信元の deny は、tun0 向けの許可より先に評価されるので、ここに入れないと塞がれる(docs/openbao-implementation-design.md「Raft の経路」)。足したルールは、外しても自動では消えない(ufw delete が要る)"
  type        = list(string)
  default     = ["8200/tcp", "8201/tcp", "179/tcp"]
}

variable "openbao_memory_high" {
  description = "OpenBao の MemoryHigh。bao-03 は RAM が 1.9GB なので、OpenBao を 1000M で抑える(OS・EasyTier・sshd の分を残す)"
  type        = string
  default     = "1000M"
}

variable "openbao_memory_max" {
  description = "OpenBao の MemoryMax。超えたら OpenBao だけが止められ、Restart=on-failure で戻る"
  type        = string
  default     = "1300M"
}

# Raft のネットワーク。EasyTier のオーバーレイ(ハブを通らない直結。docs/openbao-implementation-design.md「Raft の経路」)を使う。
# WireGuard(ハブ経由)に戻すときは、openbao_address を wg_address にし、openbao_after_units を wg-quick@wg0.service だけにする。
variable "openbao_address" {
  description = "OpenBao が listen し、cluster_addr に使うアドレス(単独、CIDR なし)。EasyTier のオーバーレイの IP(10.250.0.31)"
  type        = string
  default     = "10.250.0.31"
}

variable "openbao_after_units" {
  description = "openbao.service が起動の順序を待つ unit。オーバーレイを使うので easytier.service を含める"
  type        = list(string)
  default     = ["wg-quick@wg0.service", "easytier.service"]
}

variable "frr_overlay_enabled" {
  description = "true のとき、FRR を入れ、Inuyama の control-plane(overlay 上の 10.250.0.11/12/13)と eBGP を張る(modules/frr-overlay-peer)。10.0.0.0/24 と 192.168.1.0/24 を overlay 経由で学ぶ。有効化は 2 段階: (1) この変数だけ true で適用し、BGP の確立と経路を確認する。(2) そのあと wg_table_off を true にして適用する"
  type        = bool
  default     = true
}

variable "wg_table_off" {
  description = "true のとき、wg0 の wg-quick 設定に Table = off を入れ、AllowedIPs(10.0.0.0/24)からのカーネル経路を作らない。10.0.0.0/24 は BGP(overlay)で学ぶので、overlay 経由になる。wg_kernel_routes は PostUp で入れ直す。AllowedIPs は変えない。wg0 が再起動する(数秒、WireGuard の経路が切れる)。frr_overlay_enabled で BGP を確認したあとに、1 台ずつ適用する"
  type        = bool
  default     = true
}

variable "wg_kernel_routes" {
  description = "wg_table_off のとき、PostUp で入れる wg0 の経路(カーネル経路が要るもの)。172.31.254.0/24(hub と他のスポーク)。10.0.0.0/24 は入れない(BGP の overlay 経路を使う)"
  type        = list(string)
  default     = ["172.31.254.0/24"]
}

variable "frr_local_as" {
  description = "FRR の AS 番号(bao-03 の AS)。Inuyama(65010)・IONOS(65030)・Kubernetes 側の既存の AS と衝突させない(65041・65042 は未使用を確認済み)"
  type        = number
  default     = 65042
}

variable "frr_remote_as" {
  description = "Inuyama の control-plane が名乗る AS 番号(local-as の inuyama_asn、65010)。neighbor の remote-as に使う"
  type        = number
  default     = 65010
}

variable "frr_neighbors" {
  description = "**既定は空(2026-11-05。BGP は GRE トンネル内の frr_tunnel_neighbors だけで張る。設計書 §7-3、#461)。** 旧: eBGP の neighbor(Inuyama の control-plane の overlay の IP。k8s4 = 10.250.0.11、k8s1 = 10.250.0.12、k8s2 = 10.250.0.13)。overlay 上の経路は、EasyTier が宛先 10.0.0.x を運ばないので、ECMP に混ぜない。gre_overlay_enabled = false に戻すときは、これも元の 3 つに戻すこと"
  type        = list(string)
  default     = []
}

variable "frr_tunnel_neighbors" {
  description = "GRE トンネル(gre_overlay_enabled)の中の eBGP の neighbor(address = 対向、source = 自分のトンネル内アドレス)。gre_overlay_enabled が true のときだけ使う。旧 neighbor(frr_neighbors)と並走する。切り替えが済んだら、frr_neighbors を空にする。設計: docs/frr-gre-overlay-design.md §7"
  type = list(object({
    address = string
    source  = string
  }))
  default = [
    { address = "172.31.250.7", source = "172.31.250.6" },
    { address = "172.31.250.9", source = "172.31.250.8" },
    { address = "172.31.250.11", source = "172.31.250.10" },
  ]
}

variable "frr_import_prefixes" {
  description = "neighbor から受け取る prefix(完全一致)。10.0.0.0/24(クラスタ LAN)と 192.168.1.0/24(worker の LAN)"
  type        = list(string)
  default     = ["10.0.0.0/24", "192.168.1.0/24"]
}

# GRE トンネル(FRR をトンネル上の BGP で動かすための土台。設計書 §7 の 1・2。既定は無効)。
variable "gre_overlay_enabled" {
  description = "true のとき、EasyTier の Overlay 上に、Overlay のアドレスを両端にした GRE トンネルを張る(modules/gre-overlay-tunnel)。既定は true(2026-11-04 に有効化。bao-03 のトンネルは gre-k8s4・gre-k8s1・gre-k8s2)。false にしても、次の apply でトンネルは消えないので、手動で止める(modules/gre-overlay-tunnel/README.md)。BGP の neighbor は、まだトンネルに切り替えない(設計書 §7 の 3)。GRE と、トンネル上の 179/tcp の許可は、modules/gre-overlay-tunnel の manage_firewall(iptables の INPUT の先頭)が入れる。"
  type        = bool
  default     = true
}

variable "sealed_alert_webhook_bitwarden_id" {
  description = "OpenBao が Sealed になったときの通知先(Discord Webhook の URL)の bws の ID(issue #444)。空のときは通知を入れない。Discord でチャンネルの Webhook を作り、その URL を Bitwarden のシークレットに保存してから、ID を設定する"
  type        = string
  default     = "adf0c150-5733-4402-893b-b50d003779e2"
}

variable "cloudflared_enabled" {
  description = "OpenBao の tunnel connector(cloudflared)を入れるか(#469 Phase 2)。hardware/cloudflare に Tunnel が作られていることが前提。1台ずつ有効にする"
  type        = bool
  # 2026-12-07: bao-02 で tunnel に繋がることと外部疎通(403/200)を確認した後の2台目。
  default = true
}
