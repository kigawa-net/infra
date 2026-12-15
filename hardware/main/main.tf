# main(自宅ホスト・prod ワーカー)のホスト管理。
# 当面は opencode-backend pod 用の NFS サーバだけ。将来の main 固有設定もここに足す。
data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.ssh_key_bitwarden_id}") || exit 1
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
    if [ -z "$value" ] || [ "$value" = "null" ]; then
      echo "sudo_password: bws secret is empty" >&2
      exit 1
    fi
    jq -n --arg value "$value" '{"value": $value}'
  EOT
  ]
}

# opencode-backend pod のイメージビルド用。docker-ce は削除済みのため docker.io を入れる。
module "docker_engine" {
  source = "../modules/docker-engine"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

# opencode-backend pod が state(/home/kigawa/.local/...)と /home/kigawa/dev を
# 共有するための NFS export。切替運用 (pod と main の同時起動は SQLite 破損の恐れ)。
# baton 本体(k8s の Deployment baton、2 replicas)も、設定と状態を同じパスに
# マウントして共有する。定期送信の二重実行は baton 側の leader 選出で防ぐ。
module "nfs_server" {
  source = "../modules/nfs-server"

  host            = var.host
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value

  exports = [
    {
      path    = "/home/kigawa/.local/share/opencode"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
    {
      path    = "/home/kigawa/.local/state/opencode"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
    {
      path    = "/home/kigawa/.config/opencode"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
    {
      path    = "/home/kigawa/dev"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
    # baton の設定(baton.json / backends.json / schedules.json / history.json)と、
    # リーダー選出の leader.lock・ルーティング記録(routing.json)。
    {
      path    = "/home/kigawa/.config/baton"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
    {
      path    = "/home/kigawa/.local/state/baton"
      clients = "192.168.1.0/24"
      options = "rw,sync,no_subtree_check,no_root_squash"
    },
  ]
}
