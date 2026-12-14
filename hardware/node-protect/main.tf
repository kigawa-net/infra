# worker ノードのメモリ枯渇対策(earlyoom)をまとめて入れるモジュール。
#
# 既存の hardware/k8s-workerN の中に足すと、そのディレクトリの apply が
# 「git に無いのに state にあるもの」を毎回 destroy しようとする(2026-12 に
# main が巻き戻って containerd_prune / node_watchdog が消えた件)ため、
# 独立したディレクトリ・独立した state にして、影響範囲をこの中だけに閉じる。
#
# 背景: k8s-worker3 が 2026-12 にメモリ枯渇スパイラル(45% → 81% / swap commit
# 146% → 無応答)で落ち、132 Pod を巻き込んだ。node-watchdog は完全停止しか
# 救えないので、その手前で太ったプロセスを 1 つ落としてノードを生かす層を足す。

data "external" "ssh_key" {
  program = ["bash", "-c", <<-EOT
    source "${path.module}/../../lib/bws-retry.sh"
    value=$(bws_get_value "${var.control_plane_ssh_key_bitwarden_id}") || exit 1
    # bws が 503 等で空/null を返すと、空の値のまま SSH に進んでしまうため止める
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

module "node_earlyoom" {
  source   = "../modules/node-earlyoom"
  for_each = var.worker_hosts

  host            = each.value
  ssh_user        = var.ssh_user
  ssh_private_key = data.external.ssh_key.result.value
  sudo_password   = data.external.sudo_password.result.value
}

output "earlyoom_nodes" {
  description = "earlyoom を入れたノード"
  value       = sort(keys(module.node_earlyoom))
}
