variable "host" {
  type    = string
  default = "192.168.1.242"
}

variable "ssh_user" {
  type    = string
  default = "kigawa"
}

variable "k8s_endpoint" {
  type    = string
  default = "10.0.0.100"
}

variable "k8s_version" {
  description = "Kubernetes minor version (e.g. 1.30)"
  type        = string
  default     = "1.35"
}

variable "control_plane_host" {
  description = "kubeadm token createを実行するcontrol-planeのアドレス。他の worker と同じ 10.0.0.103(k8s1)にする。CI(ubuntu-latest)は EasyTier/WireGuard 経由で 10.0.0.0/24 に届く"
  type        = string
  default     = "10.0.0.103"
}

variable "control_plane_ssh_user" {
  type    = string
  default = "kigawa"
}

variable "control_plane_ssh_key_bitwarden_id" {
  type    = string
  default = "0393671f-6ef0-4650-be98-b364013f8644"
}

variable "control_plane_sudo_password_bitwarden_id" {
  description = "kubeadm token create を実行する control-plane(k8s1)の sudo パスワードの secret ID。join_info でのみ使う。対象ホスト(main)の sudo とは別(クラスタ共通)"
  type        = string
  default     = "52b44d60-7cab-429f-929a-b4340139b6d8"
}

variable "sudo_password_bitwarden_id" {
  description = "main の sudo パスワードの secret ID。main は自宅の開発ホストで、クラスタ共通のパスワードと異なるため、専用の secret(infra-main-sudo-password)を使う"
  type        = string
  default     = "f9100e2e-13e8-4925-805d-b51c002caa5b"
}

variable "core_router_vip" {
  description = "Core Router VIP (#241)。k8s1 / k8s2 / k8s4 の keepalived(VRRP)が持つ、LAN(192.168.1.0/24)側の仮想コアルーターの next-hop。prefix なし"
  type        = string
  default     = "192.168.1.200"
}

variable "node_name" {
  description = "main の Kubernetes ノード名。canal(Pod ネットワーク)の DaemonSet は nodeSelector の canal-cni=enabled が付いたノードにだけ入るため、このノードにラベルを付ける"
  type        = string
  default     = "main"
}

variable "node_cidr" {
  description = "ノード間の通信(kubelet の 10250/tcp、flannel の VXLAN 8472/udp)を許可する CIDR。クラスタのノードが居る自宅 LAN"
  type        = string
  default     = "192.168.1.0/24"
}

variable "k8s_api_vip" {
  description = "API サーバーの VIP(kube-vip)。main の /etc/hosts に k8s.kigawa.net として固定する。main は有線と無線の両方に DNS があり、無線側は k8s.kigawa.net を公開 IP に解決する。hostNetwork の Pod(kube-proxy など)は resolv.conf の上流を直接引くため、systemd-resolved のルーティングドメインでは防げない"
  type        = string
  default     = "10.0.0.100"
}

variable "k8s_api_hostname" {
  type    = string
  default = "k8s.kigawa.net"
}

variable "node_nic" {
  description = "main の有線 NIC。NetworkManager の接続(プロファイル)は、この NIC に紐づくものを使う"
  type        = string
  default     = "enp9s0"
}

variable "node_dns_search" {
  description = "有線の接続に設定する ipv4.dns-search(ルーティングドメイン。先頭の ~ はスクリプトが付ける)"
  type        = list(string)
  default     = ["kigawa.net", "onemc.world"]
}
