variable "host" {
  type = string
}

variable "ssh_user" {
  type = string
}

variable "ssh_private_key" {
  type      = string
  sensitive = true
}

variable "sudo_password" {
  type      = string
  sensitive = true
}

variable "easytier_version" {
  description = "導入する EasyTier のバージョン(例: 2.7.0。`v` は付けない)。既定値は置かず、各ノードで明示する(現在は 2.6.4 を採用)。Relay 切替と Direct への復帰の実測は未実施(docs/network-vpn-architecture-design.md §4.1)"
  type        = string

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+$", var.easytier_version))
    error_message = "easytier_version は 2.7.0 のような形式で指定する(`v` は付けない)。"
  }

}

variable "easytier_arch" {
  description = "配布 zip のアーキテクチャ(easytier-linux-<arch>-v<version>.zip の <arch>)"
  type        = string
  default     = "x86_64"

  validation {
    condition     = contains(["x86_64", "aarch64"], var.easytier_arch)
    error_message = "easytier_arch は x86_64 か aarch64。"
  }
}

variable "easytier_sha256" {
  description = "配布 zip(easytier_arch に対応するもの)の SHA-256。ダウンロード後に照合し、一致しなければ何も入れずに失敗する。リリースページの値ではなく、自分でダウンロードして計算した値を入れること"
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.easytier_sha256))
    error_message = "easytier_sha256 は小文字 16 進 64 文字。"
  }
}

variable "instance_name" {
  description = "EasyTier のインスタンス名(TUN インターフェース名にも使われる)"
  type        = string
  default     = "kigawa-net"
}

variable "network_name" {
  description = "EasyTier のネットワーク名"
  type        = string
}

variable "network_secret" {
  description = "EasyTier のネットワーク Secret。Bitwarden から取得して渡す(Git に平文で置かない)。ノード上では 0600 の設定ファイルにだけ書く。credential 認証のエッジでは null にし、代わりに credential_secret を渡す"
  type        = string
  sensitive   = true
  default     = null
  nullable    = true

  validation {
    condition     = var.network_secret == null || var.credential_secret == null
    error_message = "network_secret と credential_secret は同時に指定できない。ハブは前者、credential 認証のエッジは後者だけを使う。"
  }

  validation {
    condition     = !var.secure_mode_enabled || var.network_secret != null || var.credential_secret != null
    error_message = "Secure Mode には network_secret(ハブ)か credential_secret(エッジ)のどちらかが必要。どちらも無い secure は全ピアが 'local private key is not set' で落ちる(#503)。"
  }
}

variable "credential_secret" {
  description = "credential 認証のエッジが使う credential の秘密鍵(base64)。bao-02 の `easytier-cli credential generate` で発行し、Bitwarden(easytier-credential-<ノード名>)から渡す。0600 の credential.env にだけ書き、unit の EnvironmentFile から ET_CREDENTIAL として読む。TOML には書かない(TOML 経路では公開鍵の導出が行われないため)"
  type        = string
  sensitive   = true
  default     = null
  nullable    = true

  validation {
    condition     = var.credential_secret == null || var.secure_mode_enabled
    error_message = "credential_secret は secure_mode_enabled = true のときだけ渡す。非 secure のノードに置くと ET_CREDENTIAL のマージで勝手に credential モードになり overlay が分断される。"
  }
}

variable "secure_mode_enabled" {
  description = "EasyTier Secure Mode を有効にする。全参加ノードが対応バージョンであることを確認してから、移行手順に従って切り替える"
  type        = bool
  default     = false
}

variable "credential_file" {
  description = "Secure Mode の管理ノードで発行 credential を永続化するファイル。未指定なら credential 発行状態を保存しない。発行ノードは network_secret を持つハブでなければならない"
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.credential_file == null ? true : startswith(var.credential_file, "/") == true
    error_message = "credential_file は絶対パスで指定する。"
  }

  validation {
    condition     = var.credential_file == null || var.network_secret != null
    error_message = "credential_file は network_secret を持つハブ(発行ノード)でのみ指定する。エッジの認証情報と発行 DB を同じパスに置くと発行状態を壊す。"
  }
}

variable "overlay_address" {
  description = "このノードの Overlay アドレス(CIDR 付き。例: 10.250.0.11/24)"
  type        = string

  validation {
    condition     = can(cidrhost(var.overlay_address, 0))
    error_message = "overlay_address は 10.250.0.11/24 のような CIDR 形式で指定する。"
  }
}

variable "peers" {
  description = "初期接続先の公開 Peer の URI(例: tcp://203.0.113.10:11010)。特定の 1 台だけに依存しないよう、公開ノードを 2 台以上登録する。公開ノード自身は空でもよい"
  type        = list(string)
  default     = []
}

variable "listeners" {
  description = "待ち受けるリスナー。NAT 配下のノードでも、Direct P2P の確立のために既定で待ち受ける"
  type        = list(string)
  default     = ["tcp://0.0.0.0:11010", "udp://0.0.0.0:11010"]
}

variable "ufw_allow" {
  description = "ufw で受信を許可するポート(例: [\"11010/tcp\", \"11010/udp\"])。公開ノードでは、listeners に合わせて許可する(既定拒否の ufw だと、Peer が接続できない)。空なら ufw には触れない。ufw が入っていないホストでは無視する"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.ufw_allow : can(regex("^[0-9]+/(tcp|udp)$", r))])
    error_message = "ufw_allow は 11010/tcp のような形式で指定する。"
  }
}

variable "overlay_firewall" {
  description = "true のとき、ufw で、Overlay(overlay_address のネットワーク)からの受信を、overlay_allow だけに絞る(設計書 §7: Overlay に参加できることを、ホストの全ポートへのアクセスと同義にしない)。送信元アドレスで絞るため、EasyTier の設定(インターフェース名)は変えない。ICMP は ufw の before.rules で許可されるので、ping は通る。ufw が入っていないホストでは無視する"
  type        = bool
  default     = false
}

variable "overlay_allow" {
  description = "overlay_firewall が true のとき、Overlay からの受信を許可するポート(例: [\"22/tcp\"])。空なら、Overlay からは何も受けない(ICMP を除く)。一度足したルールは、このリストから外しても自動では消えない(ufw delete が要る)"
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for r in var.overlay_allow : can(regex("^[0-9]+/(tcp|udp)$", r))])
    error_message = "overlay_allow は 22/tcp のような形式で指定する。"
  }
}

variable "proxy_network" {
  description = "サブネットプロキシで Overlay 上に経路を提供するネットワーク(CIDR)。既定値は空で、BGP 経路を Overlay に流さない。設計: docs/easytier-bgp-migration-design.md"
  type        = list(string)
  default     = []
}
