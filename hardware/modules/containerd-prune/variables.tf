# containerd の未使用イメージを、rootfs が閾値を超えたときだけ削除する(kigawa-net/infra#668)。
#
# 2026-12 に worker4 が DiskPressure を繰り返した。rootfs の減り方は連続ではなく、
# Pod の一斉再作成に伴うイメージ pull で 15GiB 前後が一度に消える段状だった
# (2026-12-14 の実測: 08:29 に -14.7GiB、10:29-10:39 に -16.8GiB)。
# 1 日 1 回の prune では、その段が来た直後に 85%(DiskPressure の発動点)へ
# 到達しうる。kubelet 内蔵の image GC は stats/summary の images が 0 件に
# なる場合に動かないことがあるため、ホスト側で 1 時間ごとに見張り、
# 使用率が閾値を超えているときだけ crictl rmi --prune を実行する。
variable "host" {
  description = "対象ノードのアドレス"
  type        = string
}

variable "ssh_user" {
  description = "SSH ユーザー名"
  type        = string
}

variable "ssh_private_key" {
  description = "SSH 秘密鍵"
  type        = string
  sensitive   = true
}

variable "sudo_password" {
  description = "sudo パスワード"
  type        = string
  sensitive   = true
}

variable "threshold_percent" {
  description = "rootfs の使用率がこの % 以上のときだけ prune する"
  type        = number
  default     = 75
}

variable "schedule" {
  description = "確認の実行間隔(systemd の OnCalendar)。段は 20 分ほどで 15GiB 進むため、1 時間では取りこぼす"
  type        = string
  default     = "*:0/15"
}

variable "prune_on_install" {
  description = "インストール時に一度判定と prune を行うか"
  type        = bool
  default     = true
}
