#!/system/bin/sh
# 拦截统计：被拦截域名解析为 0.0.0.0，应用对它发起连接时会落在本机回环（lo）的 80/443 端口，
# 用 iptables 计数规则统计这些连接尝试，并累加到持久化文件中（重启、规则重置都不丢）。
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
S=$DATA/stats
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0"); MODDIR=${SELF%/scripts/*}
. "$MODDIR/scripts/powerlib.sh"
BOOTID=${BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}
BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BB=$p && break; done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi

stats_lock() {
  [ ! -L "$DATA" ] && [ ! -L "$S" ] && mkdir -p "$S" || return 1
  _stats_boot=$(cat "$BOOTID" 2>/dev/null) || return 1
  case "$_stats_boot" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
  [ "${#_stats_boot}" -le 64 ] || return 1
  _stats_lock=$S/.write-lock.$_stats_boot
  _attempts=0
  while ! (umask 077; mkdir "$_stats_lock") 2>/dev/null; do
    # The previous writer may release between mkdir failing and this check.
    [ ! -L "$_stats_lock" ] || return 1
    if [ ! -d "$_stats_lock" ] && [ -e "$_stats_lock" ]; then return 1; fi
    _attempts=$((_attempts+1)); [ "$_attempts" -lt 16 ] || return 1
    sleep 0.1 || return 1
  done
  trap 'rm -f "$_stats_lock/day" "$_stats_lock/trimmed" "$_stats_lock/baseline"; rmdir "$_stats_lock" 2>/dev/null || :' EXIT
  trap 'exit 1' HUP INT TERM
  for _stat_file in last boot total days.log skips skipdays.log; do
    [ ! -L "$S/$_stat_file" ] && { [ ! -e "$S/$_stat_file" ] || [ -f "$S/$_stat_file" ]; } || return 1
  done
}
stats_set() {
  (umask 077; set -C; printf '%s\n' "$2" > "$_stats_lock/baseline") && mv -fT "$_stats_lock/baseline" "$1"
}
read_count() {
  if [ ! -e "$1" ] && [ ! -L "$1" ]; then echo 0; return; fi
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  _stats_value=$(cat "$1" 2>/dev/null) || return 1
  case "$_stats_value" in ''|*[!0-9]*|0[0-9]*|???????????*) return 1 ;; esac
  [ "$_stats_value" -le 2147483647 ] || return 1
  echo "$_stats_value"
}

ensure_rules() {
  # 先只读确认可访问 OUTPUT；插入命令只调用一次，不因未知失败重放副作用。
  iptables -S OUTPUT >/dev/null 2>&1 || return 1
  for port in 80 443; do
    iptables -C OUTPUT -o lo -d 127.0.0.1 -p tcp --syn --dport "$port" 2>/dev/null ||
      iptables -I OUTPUT 1 -o lo -d 127.0.0.1 -p tcp --syn --dport "$port" 2>/dev/null || return 1
  done
}
read_raw() {
  # 不用管道掩盖 iptables 失败：失败、空输出或格式异常都不是零计数。
  _raw_file=$(umask 077; mktemp "$S/.iptables.XXXXXXXX" 2>/dev/null) || return 1
  # 两次都是只读探测；第二次重定向必须截断失败的部分输出，不能把两次结果合并。
  if ! iptables -w -n -v -x -L OUTPUT > "$_raw_file" 2>/dev/null &&
     ! iptables -n -v -x -L OUTPUT > "$_raw_file" 2>/dev/null; then
    rm -f "$_raw_file"; return 1
  fi
  _raw_value=$($AWK '/^[[:space:]]*Chain OUTPUT([[:space:]]|$)/{chain=1}
    /dpt:(80|443)( |$)/ && / lo / && /127\.0\.0\.1/ {
      if($1 !~ /^[0-9]+$/) bad=1
      if($0 ~ /dpt:80( |$)/) p80++
      if($0 ~ /dpt:443( |$)/) p443++
      s+=$1
    }
    END{if(!chain || bad || p80!=1 || p443!=1)exit 1; print s+0}' "$_raw_file") || { rm -f "$_raw_file"; return 1; }
  rm -f "$_raw_file" || return 1
  printf '%s\n' "$_raw_value"
}
bump_total() {
  t=$(read_count "$1") || return 1
  [ "$2" -le "$((2147483647-t))" ] || return 1
  _total_tmp=$1.tmp.$$
  [ ! -e "$_total_tmp" ] && [ ! -L "$_total_tmp" ] && [ ! -d "$1" ] && [ ! -L "$1" ] || return 1
  (umask 077; set -C; printf '%s\n' "$(( ${t:-0} + $2 ))" > "$_total_tmp") || return 1
  mv -fT "$_total_tmp" "$1" || { rm -f "$_total_tmp"; return 1; }
}
bump_day() { # 文件 增量 ：按天累加，只保留最近 120 天
  f=$1; _day_input=$f
  [ -e "$f" ] || _day_input=/dev/null
  # 并发与原子性：
  #   1) 临时文件名带 PID（守护进程和手动 harvest 会同时进来）
  #   2) 先写临时文件，再用 mv 原子替换 —— 绝不用 `> "$f"` 直接截断正式文件。
  #      以前是 `tail "$_t" > "$f"`：重定向会先清空 $f，如果这瞬间进程被杀 /
  #      文件被别处读走，历史就变成 0 行（用户反馈「前几天的数据全变 0」）。
  _t=$_stats_lock/day
  _n=$_stats_lock/trimmed
  if $AWK -v d="$(date +%F)" -v n="$2" '$1==d{$2+=n;seen=1} {print} END{if(!seen)print d, n}' "$_day_input" > "$_t" 2>/dev/null && [ -s "$_t" ] &&
     tail -n 120 "$_t" > "$_n" 2>/dev/null && [ -s "$_n" ] && mv -fT "$_n" "$f" 2>/dev/null; then
    rm -f "$_t" "$_n"; return 0
  fi
  rm -f "$_t" "$_n"; return 1
}
num() { v=$(cat "$1" 2>/dev/null); echo ${v:-0}; }
today_value() {
  [ ! -L "$1" ] || { echo unknown; return; }
  if [ ! -e "$1" ]; then echo 0; return; fi
  [ -f "$1" ] && [ -r "$1" ] || { echo unknown; return; }
  $AWK -v d="$2" '$1==d {if(++seen>1 || NF!=2 || $2 !~ /^[0-9]+$/)bad=1;t=$2} END{if(bad)exit 1; print seen?t:0}' "$1" 2>/dev/null || echo unknown
}

harvest() (
  stats_lock || return 1
  total_before=$(read_count "$S/total") || return 1
  last=$(read_count "$S/last") || return 1
  ensure_rules || return 1
  raw=$(read_raw) || return 1
  case "$raw" in ''|*[!0-9]*|???????????*) return 1;; esac
  [ "$raw" -le 2147483647 ] || return 1
  bid=$_stats_boot
  previous_boot=
  if [ -e "$S/boot" ]; then previous_boot=$(cat "$S/boot" 2>/dev/null) || return 1; fi
  if [ "$bid" != "$previous_boot" ]; then last=0; fi
  if [ "$raw" -ge "$last" ]; then d=$((raw-last)); else d=$raw; fi                                       # 规则被重建时计数回落
  [ "$d" -le "$((2147483647-total_before))" ] || return 1
  # Preserve old behavior for interrupted multi-file writes, but don't advance
  # a baseline because of a bad total or an unreadable/corrupt counter.
  stats_set "$S/last" "$raw" || return 1
  [ "$bid" = "$previous_boot" ] || stats_set "$S/boot" "$bid" || return 1
  if [ "$d" -gt 0 ]; then bump_total "$S/total" "$d" && bump_day "$S/days.log" "$d" || return 1; fi
  return 0
)

# pid 文件里的进程活着、而且确实是 stats.sh，才算「已经在跑」：
# 重启后旧 pid 很容易被别的进程占着，只看「活着」会让统计守护不再启动
running() {
  if [ -f "$DATA/stats.pid" ]; then
    read -r p < "$DATA/stats.pid" 2>/dev/null; [ -n "$p" ] || p=
    kill -0 "$p" 2>/dev/null && grep -qa /stats.sh "/proc/$p/cmdline" 2>/dev/null && return 0
  fi
  # pid 文件被软重启/升级清掉时，旧守护可能仍在运行（并占着 daemon 锁）：
  # 命令行唯一匹配才恢复记录；没有辅助函数或无法确认就保持未知。
  [ -f "$MODDIR/scripts/daemon_lock.sh" ] || return 1
  . "$MODDIR/scripts/daemon_lock.sh" 2>/dev/null || return 1
  p=$(daemon_pid_find "$MODDIR/scripts/stats.sh" daemon) || return 1
  daemon_pid_write "$DATA/stats.pid" "$p" || return 1
  return 0
}

case "$1" in
  daemon)
    if running && [ "$(cat "$DATA/stats.pid")" != "$$" ]; then exit 0; fi
    [ -d "$DATA" ] && [ ! -L "$DATA" ] || exit 1
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim stats || exit 1
    trap : USR1
    echo $$ > "$DATA/stats.pid" || exit 1
    # 统计汇总间隔按省电档位（P_STATS）：低档位更省电；nap_i 可被 USR1 立即打断
    while true; do power_load; harvest; nap_i "${P_STATS:-60}"; done ;;
  harvest) harvest && echo ok ;;
  status)
    # 守护存活不等于规则或权限有效。非等待模式探测失败可能只是锁忙，不能断言不可用。
    if running; then echo running=1; else echo running=0; fi
    if ! command -v iptables >/dev/null 2>&1; then echo ipt=0
    elif iptables -S OUTPUT >/dev/null 2>&1; then echo ipt=1
    else echo ipt=unknown; fi
    echo total=$(num "$S/total")
    td=$(date +%F)
    # 没有开屏统计文件时，也必须能显示独立的域名统计，反之亦然。
    echo today=$(today_value "$S/days.log" "$td")
    echo skips=$(num "$S/skips")
    echo skiptoday=$(today_value "$S/skipdays.log" "$td") ;;
  days) tail -n 30 "$S/days.log" 2>/dev/null ;;
  skipdays) tail -n 30 "$S/skipdays.log" 2>/dev/null ;;
  skipadd) stats_lock && bump_total "$S/skips" 1 && bump_day "$S/skipdays.log" 1 ;;
  reset)
    stats_lock || { echo 'reset-failed: 统计写锁或文件状态未知，历史未清空' >&2; exit 1; }
    r=$(read_raw) || { echo 'reset-failed: 无法读取计数，历史未清空' >&2; exit 1; }
    case "$r" in ''|*[!0-9]*) echo 'reset-failed: 计数无效，历史未清空' >&2; exit 1 ;; esac
    bid=$(cat "$BOOTID" 2>/dev/null)
    [ -n "$bid" ] || { echo 'reset-failed: 无法确认启动标识，历史未清空' >&2; exit 1; }
    _last_tmp=$S/.reset-last.$$
    _boot_tmp=$S/.reset-boot.$$
    if [ -e "$_last_tmp" ] || [ -L "$_last_tmp" ] || [ -e "$_boot_tmp" ] || [ -L "$_boot_tmp" ] ||
       [ -d "$S/last" ] || [ -L "$S/last" ] || [ -d "$S/boot" ] || [ -L "$S/boot" ]; then
      echo 'reset-failed: 基线路径异常，历史未清空' >&2; exit 1
    fi
    if ! (umask 077; set -C; printf '%s\n' "$r" > "$_last_tmp" && printf '%s\n' "$bid" > "$_boot_tmp"); then
      rm -f "$_last_tmp" "$_boot_tmp"; echo 'reset-failed: 基线准备失败，历史未清空' >&2; exit 1
    fi
    if ! mv -f "$_last_tmp" "$S/last" || ! mv -f "$_boot_tmp" "$S/boot"; then
      rm -f "$_last_tmp" "$_boot_tmp"; echo 'reset-failed: 基线提交未完成，历史未清空' >&2; exit 1
    fi
    rm -f "$S/total" "$S/days.log" "$S/skips" "$S/skipdays.log" || { echo 'reset-failed: 清理未完成' >&2; exit 1; }
    echo ok ;;
  *) echo "usage: stats.sh daemon|harvest|status|days|skipdays|skipadd|reset" ;;
esac
