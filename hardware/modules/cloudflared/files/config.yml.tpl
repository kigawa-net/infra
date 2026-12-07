# cloudflared の設定(kigawa-net/infra、hardware/modules/cloudflared が描画する)。手で編集しない。
# ingress はノード側に持つ(Tunnel は config_src=local)。同じ Tunnel に2台の connector が
# 参加し、Cloudflare 側が健康な方へ流す。
tunnel: ${tunnel_id}
credentials-file: ${credentials_path}
ingress:
  - hostname: ${hostname}
    service: ${origin}
    originRequest:
      # 裏側の TLS の名前検証をノードの証明書の名前で通す(#469 Phase 2 設計 §1)
      originServerName: ${fqdn}
  # この connector には ${hostname} だけを流す。他のホストは 404。
  - service: http_status:404
