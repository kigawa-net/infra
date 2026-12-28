#!/bin/bash
# kubelet/containerd の journal から、sandbox 予約エラーと task 削除失敗の件数を数え、
# node_exporter の textfile collector に出す。
# 2026-10-02 の worker5 障害 (containerd の "is reserved for" が 23626 回) の直接監視用。
set -u
TEXTFILE_DIR="${TEXTFILE_DIR:-/var/lib/node_exporter/textfile}"
OUT="${TEXTFILE_DIR}/kubelet_log.prom"
TMP="${OUT}.$$"
mkdir -p "$TEXTFILE_DIR" 2>/dev/null || exit 0
reserved=$(journalctl -b -u kubelet --no-pager 2>/dev/null | grep -c "is reserved for")
failed=$(journalctl -b -u containerd --no-pager 2>/dev/null | grep -c "failed to delete task")
{
  echo "# HELP kubelet_log_reserved_total kubelet ログの 'is reserved for' 件数 (起動以降)"
  echo "# TYPE kubelet_log_reserved_total counter"
  echo "kubelet_log_reserved_total ${reserved:-0}"
  echo "# HELP containerd_log_failed_delete_task_total containerd ログの 'failed to delete task' 件数 (起動以降)"
  echo "# TYPE containerd_log_failed_delete_task_total counter"
  echo "containerd_log_failed_delete_task_total ${failed:-0}"
} > "$TMP" && mv "$TMP" "$OUT"
