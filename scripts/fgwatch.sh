#!/system/bin/sh
# 前台应用监听：「应用排除」与「开屏跳过」共用同一条事件流。
# 阻塞式读取 logcat 事件日志——没有前台切换时进程完全休眠，不轮询、不创建子进程。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
EX=$DATA/excluded_apps.txt; SK=$DATA/skip_apps.txt; PIDF=$DATA/fgwatch.pid
AB="sh $MODDIR/scripts/adblock.sh"
# pid 文件里记的进程还活着、而且确实是 fgwatch.sh，才算「已经在跑」。
# 手机重启后 pid 从头分配，旧 pid 很容易被别的进程占着；只看「活着」的话，
# 新的监听一起来就以为有前辈在跑、立刻退出 —— 应用排除和开屏跳过整轮开机都不工作
other_running() {
  [ -f "$PIDF" ] || return 1; read -r op < "$PIDF" 2>/dev/null
  [ -n "$op" ] && [ "$op" != "$$" ] && kill -0 "$op" 2>/dev/null && grep -qa /fgwatch.sh "/proc/$op/cmdline" 2>/dev/null
}
if other_running; then exit 0; fi
. "$MODDIR/scripts/daemon_lock.sh" || exit 1
# pid 文件被软重启/升级清掉时，旧监听器可能仍活着并占着锁。
# 只有命令行唯一匹配时才把它的 pid 写回并退出；否则保持未知，不猜测。
command -v daemon_pid_find >/dev/null 2>&1 && _fg_recovered=$(daemon_pid_find "$MODDIR/scripts/fgwatch.sh") && {
  daemon_pid_write "$PIDF" "$_fg_recovered" && exit 0
}
daemon_claim fgwatch || exit 1
echo $$ > "$PIDF" || exit 1
_fg_owner=$$
fg_start() {
  IFS= read -r _fg_line < "/proc/$1/stat" 2>/dev/null || return 1
  _fg_fields=${_fg_line##*) }; set -- $_fg_fields
  [ "$#" -ge 20 ] && [ "$1" != Z ] || return 1
  _fg_identity=${20}
}
fg_start "$_fg_owner" || exit 1
_fg_started=$_fg_identity
# A restarted watcher has no trustworthy observation until a new event arrives.
rm -f "$DATA/foreground.pkg"
_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
case "$_boot" in ''|*[!A-Fa-f0-9-]*) _boot=unknown ;; esac
STATE_LOCK=$DATA/state.lock.$_boot
state_lock() {
  _wait=0
  until mkdir "$STATE_LOCK" 2>/dev/null; do
    _wait=$((_wait + 1))
    [ "$_wait" -lt 10 ] || return 1
    sleep 1
  done
  return 0
}

# 以下函数全部使用 shell 内建命令，处理事件时不 fork
in_list() { # 包名 列表文件
  while IFS= read -r l; do [ "$l" = "$1" ] && return 0; done < "$2" 2>/dev/null
  return 1
}
parse() { # 事件行 → PKG（形如 [0,com.pkg/.Activity,reason] 或 [0,123,4,com.pkg/.Act]）
  PKG=; rest=${1#*\[}; [ "$rest" = "$1" ] && return 1; rest=${rest%\]*}
  oldifs=$IFS; IFS=,; set -f; set -- $rest; IFS=$oldifs; set +f
  for t in "$@"; do
    case $t in
      */*) c=${t%%/*}; case $c in ''|*[!A-Za-z0-9_.]*) ;; *.*) PKG=$c; return 0;; esac ;;
    esac
  done
  return 1
}

while true; do
  t0=$(date +%s); last=
  logcat -b events -v brief -T 1 wm_set_resumed_activity:I wm_resume_activity:I am_resume_activity:I '*:S' 9<&- 2>/dev/null | while IFS= read -r line; do
    parse "$line" || continue
    fg_start "$_fg_owner" && [ "$_fg_identity" = "$_fg_started" ] || break
    [ "$PKG" = "$last" ] && continue                 # 同一应用内的页面切换：忽略
    last=$PKG
    # Mark observations unknown while waiting, including on timeout; never reuse stale state.
    rm -f "$DATA/foreground.pkg"
    if ! state_lock; then last=; continue; fi
    if ! fg_start "$_fg_owner" || [ "$_fg_identity" != "$_fg_started" ]; then rmdir "$STATE_LOCK" 2>/dev/null; break; fi
    printf '%s\n' "$PKG" > "$DATA/foreground.pkg.tmp.$$" && mv -f "$DATA/foreground.pkg.tmp.$$" "$DATA/foreground.pkg"
    # —— 应用排除：排除的应用在前台时暂停拦截，离开后恢复
    if [ ! -f "$DATA/suspended" ]; then
      if in_list "$PKG" "$EX"; then [ -f "$DATA/paused" ] || ADB_STATE_LOCK_HELD=1 $AB pause >/dev/null 2>&1
      elif [ -f "$DATA/paused" ]; then ADB_AUTOMATIC_RESUME=1 ADB_STATE_LOCK_HELD=1 $AB resume >/dev/null 2>&1; fi
    fi
    rmdir "$STATE_LOCK" 2>/dev/null
    # —— 开屏跳过：只在「切换进入」所选应用时触发，且同一应用 45 秒内最多一次
    if in_list "$PKG" "$SK"; then
      now=$(date +%s); ts=0; read -r ts < "$DATA/skip_ts.$PKG" 2>/dev/null
      if [ $((now - ${ts:-0})) -ge 45 ]; then
        echo "$now" > "$DATA/skip_ts.$PKG"
        ( sh "$MODDIR/scripts/skip.sh" routine "$PKG" >/dev/null 2>&1 ) &
      fi
    fi
  done 9<&-
  # 读不到事件日志时不要空转：等一会儿再试
  t1=$(date +%s); if [ $((t1 - t0)) -lt 5 ]; then sleep 60 9<&-; else sleep 2 9<&-; fi
done
