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

ipt() { iptables -w "$@" 2>/dev/null || iptables "$@" 2>/dev/null; }
ensure_rules() {
  for port in 80 443; do
    ipt -C OUTPUT -o lo -d 127.0.0.1 -p tcp --syn --dport $port || ipt -I OUTPUT 1 -o lo -d 127.0.0.1 -p tcp --syn --dport $port
  done
}
read_raw() { ipt -n -v -x -L OUTPUT | $AWK '/dpt:(80|443)( |$)/ && / lo / && /127\.0\.0\.1/ {s+=$1} END{print s+0}'; }
bump_total() { t=$(cat "$1" 2>/dev/null); echo $(( ${t:-0} + $2 )) > "$1"; }
bump_day() { # 文件 增量 ：按天累加，只保留最近 120 天
  f=$1; touch "$f"
  # 并发与原子性：
  #   1) 临时文件名带 PID（守护进程和手动 harvest 会同时进来）
  #   2) 先写临时文件，再用 mv 原子替换 —— 绝不用 `> "$f"` 直接截断正式文件。
  #      以前是 `tail "$_t" > "$f"`：重定向会先清空 $f，如果这瞬间进程被杀 /
  #      文件被别处读走，历史就变成 0 行（用户反馈「前几天的数据全变 0」）。
  _t="$f.tmp.$$"
  _n="$f.new.$$"
  if $AWK -v d="$(date +%F)" -v n="$2" '$1==d{$2+=n;seen=1} {print} END{if(!seen)print d, n}' "$f" > "$_t" 2>/dev/null && [ -s "$_t" ]; then
    # 只保留最近 120 天，写入新文件后再原子替换
    if tail -n 120 "$_t" > "$_n" 2>/dev/null && [ -s "$_n" ]; then
      mv -f "$_n" "$f" 2>/dev/null || cp -f "$_n" "$f" 2>/dev/null
    fi
  fi
  # 无论成功失败都清掉临时文件（原来的 $f 一个字节都没动过）
  rm -f "$_t" "$_n"
}
num() { v=$(cat "$1" 2>/dev/null); echo ${v:-0}; }

harvest() {
  ensure_rules
  raw=$(read_raw); case "$raw" in ''|*[!0-9]*) return 1;; esac
  bid=$(cat "$BOOTID" 2>/dev/null)
  if [ "$bid" != "$(cat "$S/boot" 2>/dev/null)" ]; then echo 0 > "$S/last"; echo "$bid" > "$S/boot"; fi   # 重启后内核计数从 0 开始
  last=$(num "$S/last")
  if [ "$raw" -ge "$last" ]; then d=$((raw-last)); else d=$raw; fi                                       # 规则被重建时计数回落
  echo "$raw" > "$S/last"
  if [ "$d" -gt 0 ]; then bump_total "$S/total" "$d"; bump_day "$S/days.log" "$d"; fi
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
    # 慢的根源是 iptables -w -S：要抢 xtables 锁，手机上几百毫秒到 2 秒，
    # 而界面每次刷新都要问一次。守护在跑说明后端本来就可用，直接报 1 即可；
    # 只有守护没跑时才真的去探测一次（这时用户本来也在等）。
    if running; then echo running=1; echo ipt=1
    else
      echo running=0
      if ipt -S OUTPUT >/dev/null; then echo ipt=1; else echo ipt=0; fi
    fi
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
  skipadd) bump_total "$S/skips" 1; bump_day "$S/skipdays.log" 1 ;;
  reset)
    rm -f "$S/total" "$S/days.log" "$S/skips" "$S/skipdays.log"
    r=$(read_raw); echo "${r:-0}" > "$S/last"; echo "$(cat "$BOOTID" 2>/dev/null)" > "$S/boot"; echo ok ;;
  *) echo "usage: stats.sh daemon|harvest|status|days|skipdays|skipadd|reset" ;;
esac
