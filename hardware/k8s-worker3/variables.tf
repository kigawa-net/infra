variable "host" {
  type    = string
  default = "192.168.1.130"
}

variable "server_ip" {
  type    = string
  default = "10.0.0.30"
}

variable "ssh_user" {
  type    = string
  default = "kigawa"
}

variable "ssh_key_bitwarden_id" {
  type    = string
  default = "0393671f-6ef0-4650-be98-b364013f8644"
}

variable "sudo_password_bitwarden_id" {
  type    = string
  default = "52b44d60-7cab-429f-929a-b4340139b6d8"
}

variable "k8s_version" {
  type    = string
  default = "1.30"
}

variable "k8s_endpoint" {
  type    = string
  default = "10.0.0.100"
}

variable "control_plane_host" {
  description = "kubeadm token createを実行するcontrol-planeのアドレス。ホスト名(k8s1)は自己ホストランナーでしか解決できず、ubuntu-latest(WireGuard経由)では空のtokenになるためIPで指定する(k8s1 = 10.0.0.103)"
  type        = string
  default     = "10.0.0.103"
}

variable "control_plane_ssh_user" {
  type    = string
  default = "kigawa"
}

variable "pod_network_cidr" {
  type    = string
  default = "10.244.0.0/16"
}

variable "cni_manifest_url" {
  type    = string
  default = "https://raw.githubusercontent.com/flannel-io/flannel/v0.27.3/Documentation/kube-flannel.yml"
}

variable "bgp_local_as" {
  type    = number
  default = 64512
}

variable "bgp_peers" {
  type = list(object({
    ip   = string
    as   = number
  }))
  default = []
}

variable "image_gc_high_threshold_percent" {
  description = "kubeletがコンテナイメージの自動GCを開始するディスク使用率のしきい値"
  type        = number
  default     = 70
}

variable "image_gc_low_threshold_percent" {
  description = "kubeletがコンテナイメージの自動GCを停止するディスク使用率のしきい値"
  type        = number
  default     = 60
}

variable "max_pods" {
  description = "kubelet の maxPods。上限110では worker3 が足りなくなったため 150 に引き上げ済み(2026-12-08 手動適用)。本モジュールはその状態をコード化する"
  type        = number
  default     = 150
}

variable "core_router_vip" {
  description = "Core Router VIP (#241)。k8s1 / k8s2 / k8s4 の keepalived(VRRP)が持つ、LAN(192.168.1.0/24)側の仮想コアルーターの next-hop。prefix なし"
  type        = string
  default     = "192.168.1.200"
}
