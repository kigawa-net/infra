# ソフトウェアウォッチドッグ(softdog + systemd)で、ハードハング時の自動復旧を行う(kigawa-net/infra#669)。
#
# 2026-12-09、worker3 がメモリ枯渇スパイラルで応答不能になり、SSH も kubelet も
# 死に、1 時間以上 NotReady のままだった。watchdog があれば、ハング検知から
# 1 分以内に自動で再起動していた。softdog(カーネルのソフトウェア実装)を
# 使うため、HW watchdog が無いノードでも動く。
#
# 適用は再起動不要だが、watchdog デバイスの open は起動時に行われるため、
# 有効化は次回起動時からになる。強制再起動はしない。
#
# 注意: これは「systemd が pet できなくなるレベルのハング」だけを救う。
# thrash 中も pet が通る場合は発動しない。その経路は memory limits と
# アラート(node-memory-commit-rules)で抑える。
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

variable "runtime_watchdog_sec" {
  description = "systemd が /dev/watchdog を pet する間隔の上限。これを超えると自動再起動"
  type        = string
  default     = "30s"
}

variable "reboot_watchdog_sec" {
  description = "再起動処理が終わらない場合に強制リセットするまでの時間"
  type        = string
  default     = "5min"
}
