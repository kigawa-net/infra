# ノードのメモリ枯渇でハングする前に、太ったプロセスを 1 つ落とす(earlyoom)。
#
# 2026-12 に k8s-worker3 が「45% → 81%(swap commit 146%)→ 無応答」の順で落ちた。
# eviction は発動せず、ノードごと沈黙して 132 Pod を巻き込んだ。node-watchdog は
# 「完全に固まった後」しか救えないため、その手前で 1 プロセスだけ落として
# ノードを生かす層が要る。kernel OOM killer は memcg の都合で発動が遅く、
# swap を食い潰してから動くので、ここでは MemAvailable / swap を見て先に動く
# earlyoom を使う(既定は mem 10% / swap 10% を下回ったら発動)。
#
# 落として困るもの(etcd / apiserver / kubelet / containerd / sshd)は --avoid で除外し、
# 落ちても再起動で戻るもの(llama-server / node など)を --prefer で優先する。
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

variable "min_mem_percent" {
  description = "MemAvailable がこの % を下回ったら発動する(earlyoom -m)"
  type        = number
  default     = 10
}

variable "min_swap_percent" {
  description = "空き swap がこの % を下回ったら発動する(earlyoom -s)。swap 無しのノードでは効かない"
  type        = number
  default     = 10
}

variable "avoid_regex" {
  description = "落としてはいけないプロセス。ノードの土台(API / etcd / ランタイム / SSH)を並べる"
  type        = string
  default     = "(^|/)(systemd|systemd-.*|sshd|dbus-daemon|kubelet|kube-apiserver|kube-controller-manager|kube-scheduler|kube-proxy|etcd|containerd|containerd-shim.*|dockerd|runsvdir|pause|sudo|bash|sh)$"
}

variable "prefer_regex" {
  description = "先に落としたいプロセス。Pod が再作成されれば戻るもの(LLM / アプリのランタイム)を並べる"
  type        = string
  default     = "(^|/)(llama-server|qwen.*|ollama|python3?|node|bun|deno|java|code-server|mc-server.*)$"
}
