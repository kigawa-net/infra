# OpenBao の設定(kigawa-net/infra、hardware/modules/openbao-node が描画する)。手で編集しない。
# 変更は Terraform 側(変数)で行い、適用すると再起動する。
# 証明書(/etc/openbao/tls)は、ノード自身が certbot で発行・更新する。秘密鍵をこのファイルに入れない。

ui            = true
log_format    = "json"
# OpenBao 2.x は mlock をやめた(disable_mlock を書くと、起動に失敗する)。メモリを swap に出さない対策は、swap を無効にする(このホストは swap なし)か、暗号化する

# api_addr は証明書の名前(fqdn。/etc/hosts で、このノードのアドレスに向けている)
# cluster_addr は Raft のネットワーク上の固定 IP(8201 はピア同士の raft 通信。WireGuard か、EasyTier のオーバーレイ)
api_addr     = "https://${fqdn}:8200"
cluster_addr = "https://${wg_address}:8201"

storage "raft" {
  path    = "/var/lib/openbao"
  node_id = "${node_id}"
%{ for p in peers ~}

  # ピアの証明書は公開 CA(Let's Encrypt)で発行されるので、OS の信頼ストアで検証する(leader_ca_cert_file は不要)
  retry_join {
    leader_api_addr = "https://${p.fqdn}:8200"
  }
%{ endfor ~}
}

# Raft のネットワーク(Overlay/WireGuard)用。
listener "tcp" {
  address         = "${wg_address}:8200"
  cluster_address = "${wg_address}:8201"
  tls_cert_file   = "/etc/openbao/tls/tls.crt"
  tls_key_file    = "/etc/openbao/tls/tls.key"
  tls_min_version = "tls13"
}

# ループバック(bao CLI 用)。
listener "tcp" {
  address         = "127.0.0.1:8200"
  cluster_address = "127.0.0.1:8201"
  tls_cert_file   = "/etc/openbao/tls/tls.crt"
  tls_key_file    = "/etc/openbao/tls/tls.key"
  tls_min_version = "tls13"
}

%{ if public_listener_enabled ~}
# 公開インターフェース用(外部からのブラウザアクセス)。
listener "tcp" {
  address         = "${host}:8200"
  tls_cert_file   = "/etc/openbao/tls/tls.crt"
  tls_key_file    = "/etc/openbao/tls/tls.key"
  tls_min_version = "tls13"
}
%{ endif ~}

# メトリクスは認証必須。Prometheus は、sys/metrics の read だけを持つ専用 token で scrape する。
%{ if metrics_auth_field_enabled ~}
telemetry {
  unauthenticated_metrics_access = false
}
%{ endif ~}

# 監査デバイス(宣言的。OpenBao 2.x は、API(sys/audit)での有効化を拒否する)。
# 起動と SIGHUP のときに、アクティブなノードで有効になる。全ノードで同じ設定にする。
# 2 つ以上を有効にする: どれか 1 つでも書けるうちは動き続ける。全部が書けなくなると、OpenBao は全リクエストを拒否する。
# 秘密の値は HMAC でハッシュ化されて記録される(ログ自体は、機密として扱う)。
audit "file" "file" {
  description = "監査ログ(/var/log/openbao/audit.log)。logrotate が日次で回し、SIGHUP で開き直す"
  options {
    file_path = "/var/log/openbao/audit.log"
    mode      = "0600"
  }
}

audit "syslog" "syslog" {
  description = "監査ログ(syslog。ジャーナルに入る)。ファイルが書けなくなったときの、もう 1 つの経路"
  options {
    tag      = "openbao-audit"
    facility = "AUTH"
  }
}
