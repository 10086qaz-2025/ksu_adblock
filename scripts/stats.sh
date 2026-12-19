#!/system/bin/sh
# 拦截统计：被拦截域名解析为 0.0.0.0，应用对它发起连接时会落在本机回环（lo）的 80/443 端口，
# 用 iptables 计数规则统计这些连接尝试，并累加到持久化文件中（重启、规则重置都不丢）。
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
S=$DATA/stats; mkdir -p "$S"
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0"); MODDIR=${SELF%/scripts/*}
. "$MODDIR/scripts/powerlib.sh"
BOOTID=${BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}
BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BB=$p && break; done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi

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
  if [ -e "$1" ] || [ -L "$1" ]; then
    [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
    t=$(cat "$1" 2>/dev/null) || return 1
    case "$t" in ''|*[!0-9]*) return 1 ;; esac
  else t=0; fi
  _total_tmp=$1.tmp.$$
  [ ! -e "$_total_tmp" ] && [ ! -L "$_total_tmp" ] && [ ! -d "$1" ] && [ ! -L "$1" ] || return 1
  (umask 077; set -C; printf '%s\n' "$(( ${t:-0} + $2 ))" > "$_total_tmp") || return 1
  mv -f "$_total_tmp" "$1" || { rm -f "$_total_tmp"; return 1; }
}
bump_day() { # 文件 增量 ：按天累加，只保留最近 120 天
  f=$1; touch "$f" || return 1
  # 并发与原子性：
  #   1) 临时文件名带 PID（守护进程和手动 harvest 会同时进来）
  #   2) 先写临时文件，再用 mv 原子替换 —— 绝不用 `> "$f"` 直接截断正式文件。
  #      以前是 `tail "$_t" > "$f"`：重定向会先清空 $f，如果这瞬间进程被杀 /
  #      文件被别处读走，历史就变成 0 行（用户反馈「前几天的数据全变 0」）。
  _t="$f.tmp.$$"
  _n="$f.new.$$"
  if $AWK -v d="$(date +%F)" -v n="$2" '$1==d{$2+=n;seen=1} {print} END{if(!seen)print d, n}' "$f" > "$_t" 2>/dev/null && [ -s "$_t" ] &&
     tail -n 120 "$_t" > "$_n" 2>/dev/null && [ -s "$_n" ] && mv -f "$_n" "$f" 2>/dev/null; then
    rm -f "$_t" "$_n"; return 0
  fi
  rm -f "$_t" "$_n"; return 1
}
num() { v=$(cat "$1" 2>/dev/null); echo ${v:-0}; }

harvest() {
  ensure_rules || return 1
  raw=$(read_raw) || return 1
  case "$raw" in ''|*[!0-9]*) return 1;; esac
  bid=$(cat "$BOOTID" 2>/dev/null)
  [ -n "$bid" ] || return 1
  if [ "$bid" != "$(cat "$S/boot" 2>/dev/null)" ]; then echo 0 > "$S/last" && echo "$bid" > "$S/boot" || return 1; fi   # 重启后内核计数从 0 开始
  last=$(num "$S/last")
  if [ "$raw" -ge "$last" ]; then d=$((raw-last)); else d=$raw; fi                                       # 规则被重建时计数回落
  echo "$raw" > "$S/last" || return 1
  if [ "$d" -gt 0 ]; then bump_total "$S/total" "$d" && bump_day "$S/days.log" "$d" || return 1; fi
  return 0
}

# pid 文件里的进程活着、而且确实是 stats.sh，才算「已经在跑」：
# 重启后旧 pid 很容易被别的进程占着，只看「活着」会让统计守护不再启动
running() {
  [ -f "$DATA/stats.pid" ] || return 1
  read -r p < "$DATA/stats.pid" 2>/dev/null; [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null && grep -qa /stats.sh "/proc/$p/cmdline" 2>/dev/null
}

case "$1" in
  daemon)
    if running && [ "$(cat "$DATA/stats.pid")" != "$$" ]; then exit 0; fi
    trap : USR1
    echo $$ > "$DATA/stats.pid"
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
    # 一次 awk 同时取今日拦截和今日跳过，不再跑两遍（两遍各自读文件 + fork）
    set -- $($AWK -v d="$td" -v f1="$S/days.log" -v f2="$S/skipdays.log" '
      FILENAME==f1 && $1==d {t=$2}
      FILENAME==f2 && $1==d {k=$2}
      END {print (t==""?0:t), (k==""?0:k)}' "$S/days.log" "$S/skipdays.log" 2>/dev/null)
    echo today=${1:-0}
    echo skips=$(num "$S/skips")
    echo skiptoday=${2:-0} ;;
  days) tail -n 30 "$S/days.log" 2>/dev/null ;;
  skipdays) tail -n 30 "$S/skipdays.log" 2>/dev/null ;;
  skipadd) bump_total "$S/skips" 1 && bump_day "$S/skipdays.log" 1 ;;
  reset)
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
