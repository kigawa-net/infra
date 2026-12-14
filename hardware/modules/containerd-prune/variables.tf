# containerd の未使用イメージを定期削除する(kigawa-net/infra#668)。
#
# 2026-12 に worker4 が DiskPressure を繰り返した。rootfs が 85% に達する一方、
# ノード上の Pod の書き込みは 1Gi 程度しかなく、残りは containerd のイメージが
# 占めていた。kubelet の image GC は imageFs を正しく数えられないことがあり
# (stats/summary の images が 0 件になる)、その場合は何も削除されない。
# worker3 の bootstrap に同じ timer があり実績があるため、モジュール化して
# 他のノードにも適用できるようにする。
#
# インストール時に一度 prune を実行する(空きが戻る)。Pod の再起動時に
# イメージを取り直す可能性はあるが、未使用のものだけが対象。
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

variable "schedule" {
  description = "prune の実行間隔(systemd の OnCalendar)。utc で毎日 18 時 = JST 3 時"
  type        = string
  default     = "*-*-* 18:00:00"
}

variable "prune_on_install" {
  description = "インストール時に一度 prune を実行するか(空き容量をすぐ戻す)"
  type        = bool
  default     = true
}
