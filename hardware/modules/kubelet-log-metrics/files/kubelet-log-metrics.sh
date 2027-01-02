#!/bin/bash
# kubelet/containerd の journal から、sandbox 予約エラーと task 削除失敗の件数を数え、
# node_exporter の textfile collector に出す。
# 2026-10-02 の worker5 障害 (containerd の "is reserved for" が 23626 回) の直接監視用。
#
# 2027-01-02: 毎分 boot 以降の journal 全体を走査すると、journal が大きいノード
# (CI の containerd ログが溜まる worker3 など) では 1 回に 1 分近くかかり CPU を
# 常時消費し続ける。そのため journald の cursor を保存し、前回以降の新規行だけを
# 数えて累積する。初回と cursor が無効なときは boot 以降を全走査して数え直す。
set -u
TEXTFILE_DIR="${TEXTFILE_DIR:-/var/lib/node_exporter/textfile}"
STATE_DIR="${STATE_DIR:-/var/lib/kubelet-log-metrics}"
OUT="${TEXTFILE_DIR}/kubelet_log.prom"
TMP="${OUT}.$$"
mkdir -p "$TEXTFILE_DIR" "$STATE_DIR" 2>/dev/null || exit 0

to_us() { # 1234567890.123456 -> マイクロ秒
  local s="${1%.*}" f="${1#*.}"
  f="${f}000000"
  f="${f:0:6}"
  echo $(( s * 1000000 + 10#$f ))
}

# update_counter <unit> <pattern> <state-name>
# 累積件数をグローバル変数 counter_value に返す。
counter_value=0
update_counter() {
  local unit="$1" pattern="$2" name="$3"
  local state="$STATE_DIR/${name}.state"
  local cur_boot saved_boot="" count=0 cursor="" last_us=0
  cur_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)
  # shellcheck disable=SC1090
  [ -r "$state" ] && . "$state"
  # 再起動したら (boot 以降の件数なので) 数え直す。
  if [ "$saved_boot" != "$cur_boot" ]; then
    count=0
    cursor=""
    last_us=0
  fi

  local out="" first="" first_us
  if [ -n "$cursor" ]; then
    out=$(journalctl -b -u "$unit" --after-cursor="$cursor" --show-cursor --no-pager -o short-unix 2>/dev/null)
    first=$(printf '%s\n' "$out" | head -n 1 | awk '{print $1}')
    if [ -z "$out" ]; then
      : # 出力なし: cursor/count は維持
    elif [[ "$first" =~ ^[0-9]+\.[0-9]+$ ]]; then
      first_us=$(to_us "$first")
      # cursor が無効なとき journalctl は先頭から出力する。先頭時刻が前回処理分より
      # 5 秒以上巻き戻っていたら無効とみなし、boot 以降を全走査して数え直す。
      if [ "$first_us" -lt $(( last_us - 5000000 )) ]; then
        out=$(journalctl -b -u "$unit" --show-cursor --no-pager -o short-unix 2>/dev/null)
        count=0
      fi
    elif [[ "$first" == "--" ]]; then
      : # 新規エントリなし (cursor 行だけ)
    else
      out=$(journalctl -b -u "$unit" --show-cursor --no-pager -o short-unix 2>/dev/null)
      count=0
    fi
  else
    out=$(journalctl -b -u "$unit" --show-cursor --no-pager -o short-unix 2>/dev/null)
    count=0
  fi

  local added new_cursor last_line
  added=$(printf '%s\n' "$out" | grep -c -- "$pattern")
  count=$(( count + added ))
  new_cursor=$(printf '%s\n' "$out" | sed -n 's/^-- cursor: //p' | tail -n 1)
  if [ -n "$new_cursor" ]; then
    cursor="$new_cursor"
  fi
  last_line=$(printf '%s\n' "$out" | grep -E '^[0-9]+\.[0-9]+ ' | tail -n 1 | awk '{print $1}')
  if [ -n "$last_line" ]; then
    last_us=$(to_us "$last_line")
  fi
  {
    printf 'saved_boot=%q\n' "$cur_boot"
    printf 'count=%d\n' "$count"
    printf 'cursor=%q\n' "$cursor"
    printf 'last_us=%d\n' "$last_us"
  } > "${state}.$$" && mv "${state}.$$" "$state"
  counter_value=$count
}

update_counter kubelet "is reserved for" kubelet
reserved=$counter_value
update_counter containerd "failed to delete task" containerd
failed=$counter_value

{
  echo "# HELP kubelet_log_reserved_total kubelet ログの 'is reserved for' 件数 (起動以降)"
  echo "# TYPE kubelet_log_reserved_total counter"
  echo "kubelet_log_reserved_total ${reserved:-0}"
  echo "# HELP containerd_log_failed_delete_task_total containerd ログの 'failed to delete task' 件数 (起動以降)"
  echo "# TYPE containerd_log_failed_delete_task_total counter"
  echo "containerd_log_failed_delete_task_total ${failed:-0}"
} > "$TMP" && mv "$TMP" "$OUT"
