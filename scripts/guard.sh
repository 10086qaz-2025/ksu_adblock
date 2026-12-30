#!/system/bin/sh
# 守护管理：开机时由 service.sh 启动；WebUI 保存设置后调用 ensure。
# 按需启动后台进程（没有用到的功能不运行任何进程），挂掉自动拉起，并执行每日自动更新。
# 自身按间隔醒来检查进程，命令行核验使用只读 grep。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
mkdir -p "$DATA"
. "$MODDIR/scripts/powerlib.sh"
. "$MODDIR/scripts/daemon_lock.sh" 2>/dev/null
GLOG=$DATA/guard.log
spawned=0

glog() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$GLOG"; tail -n 60 "$GLOG" > "$GLOG.t" && cat "$GLOG.t" > "$GLOG"; rm -f "$GLOG.t"; }
# 进程是否在跑：pid 文件 + 脚本名。读取 /proc，不把僵尸当作存活；
# 另外要求这个 pid 确实就是那个脚本 —— 手机重启后 pid 从头分配，上一轮留下的 pid 文件
# 很容易正好被别的进程占着。只看「活着」会以为守护还在跑，于是不再启动
#（统计、应用排除、开屏跳过、自动更新、挂载看门狗整轮开机都不工作），升级迁移时还可能对着它发信号。
# 每次都核实命令行：进程退出后 PID 可能被其他进程复用。
alive() { # pid 文件 脚本名（如 fgwatch.sh）
  [ -f "$1" ] || return 1; read -r p < "$1" 2>/dev/null; [ -n "$p" ] || return 1
  [ -r "/proc/$p/stat" ] || return 1; read -r st < "/proc/$p/stat" 2>/dev/null; st=${st##*) }; [ "${st%% *}" != Z ] || return 1
  grep -qa -- "/$2" "/proc/$p/cmdline" 2>/dev/null || return 1
}
# pid 文件可能被软重启/升级清掉，而旧 worker 仍活着并占着 daemon 锁：
# 先恢复真实 pid 记录再判断，否则状态永远显示「没在跑」，还会反复尝试启动、
# 新 worker 抢不到锁又立刻退出（用户反馈的状态不更新、暂停到期不恢复）。
# 恢复失败时不猜测；alive() 本身保持不变，仍只按 pid 文件与命令行核对。
recover_pid() { # <pid 文件名> <脚本名> [必需参数]
  command -v daemon_pid_find >/dev/null 2>&1 || return 1
  command -v daemon_pid_write >/dev/null 2>&1 || return 1
  _rcv=$(daemon_pid_find "$MODDIR/scripts/$2" "$3") || return 1
  daemon_pid_write "$DATA/$1" "$_rcv" || return 1
  return 0
}
gd_alive() { alive "$DATA/guard.pid" guard.sh || { recover_pid guard.pid guard.sh daemon && alive "$DATA/guard.pid" guard.sh; }; }
fg_alive() { alive "$DATA/fgwatch.pid" fgwatch.sh || { recover_pid fgwatch.pid fgwatch.sh && alive "$DATA/fgwatch.pid" fgwatch.sh; }; }
lr_alive() { alive "$DATA/learn.pid" learn.sh || { recover_pid learn.pid learn.sh daemon && alive "$DATA/learn.pid" learn.sh; }; }
st_alive() { alive "$DATA/stats.pid" stats.sh || { recover_pid stats.pid stats.sh daemon && alive "$DATA/stats.pid" stats.sh; }; }
nonblank() { [ -s "$1" ] || return 1; while IFS= read -r l; do [ -n "$l" ] && return 0; done < "$1"; return 1; }
spawn() {
  if sh "$MODDIR/scripts/spawn.sh" "+$DATA/daemon.log" sh "$@" 9<&- >/dev/null 2>&1; then
    spawned=1 # 仅已提交，后续仍须检查 worker 状态
  else
    glog "后台启动提交失败：$1"
    return 1
  fi
}
kill_tree() { # 脚本名（如 fgwatch.sh）：整组结束（含 logcat 等子进程）
  # 先核对命令行再发信号：pid 文件可能是上一轮开机留下的，那个 pid 现在是别的进程
  f=$DATA/${1%.sh}.pid; [ -f "$f" ] || return 0; read -r p < "$f" 2>/dev/null
  if [ -n "$p" ] && grep -qa -- "/$1" "/proc/$p/cmdline" 2>/dev/null; then
    kill -TERM "-$p" 2>/dev/null; kill -TERM "$p" 2>/dev/null; pkill -P "$p" 2>/dev/null
  fi
  rm -f "$f"
}

cur_ver() { sed -n 's/^versionCode=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1; }
migrate() { # 模块升级后，旧版本遗留的后台进程还在跑旧代码：先全部结束，再重新拉起
  v=$(cur_ver); [ -n "$v" ] || return 0
  [ "$(cat "$DATA/daemons.ver" 2>/dev/null)" = "$v" ] && return 0
  glog "版本变化（$v）；不凭旧 PID 终止进程，首次升级请完整重启"
  # 升级后旧进程已结束，暂停状态没人会恢复它，这里解掉避免整机永久无拦截。
  # 但仅当「fgwatch 确实没在跑」时才解；还在跑就交给它自己管。
  if [ -f "$DATA/paused" ] && [ ! -f "$DATA/suspended" ] && ! fg_alive && ! nonblank "$DATA/excluded_apps.txt"; then
    ADB_AUTOMATIC_RESUME=1 sh "$MODDIR/scripts/adblock.sh" resume >/dev/null 2>&1
  fi
  echo "$v" > "$DATA/daemons.ver"; sleep 1
}

ensure_all() {
  want=0; nonblank "$DATA/excluded_apps.txt" && want=1; nonblank "$DATA/skip_apps.txt" && want=1
  if [ $want = 1 ]; then
    fg_alive || { glog "尝试启动：前台监听"; spawn "$MODDIR/scripts/fgwatch.sh"; }
  elif fg_alive; then
    glog "停止：前台监听（排除 / 跳过列表都为空）"; kill_tree fgwatch.sh
  fi
  # 监听没在运行时，不能让「应用排除」造成的暂停一直挂着。
  # 但「临时暂停」（suspend）是用户主动要求停的，到期由下面的 suspend 检查负责恢复，
  # 这里不能碰 —— 否则用户点「暂停 15 分钟」，60 秒后就被守护进程拉回拦截了（实机反馈就是这个）。
  if [ -f "$DATA/paused" ] && [ ! -f "$DATA/suspended" ] && ! fg_alive && ! nonblank "$DATA/excluded_apps.txt"; then
    glog "监听未运行，恢复拦截"; ADB_AUTOMATIC_RESUME=1 sh "$MODDIR/scripts/adblock.sh" resume >/dev/null 2>&1
  fi
  if nonblank "$DATA/monitor_apps.txt"; then
    lr_alive || { glog "尝试启动：应用监控"; spawn "$MODDIR/scripts/learn.sh" daemon; }
  elif lr_alive; then glog "停止：应用监控（列表为空）"; kill_tree learn.sh; fi
  st_alive || { glog "尝试启动：统计"; spawn "$MODDIR/scripts/stats.sh" daemon; }
  if [ -f "$DATA/firewall.managed.state" ]; then
    sh "$MODDIR/scripts/firewall_managed.sh" ensure 9<&- >/dev/null 2>&1 || :
  fi
  # 临时暂停（银行/游戏检测挂载时用）到期自动恢复，用户不用记着手动打开
  if [ -f "$DATA/suspended" ]; then
    _u=; [ -L "$DATA/suspend.until" ] || _u=$(cat "$DATA/suspend.until" 2>/dev/null)
    _now=$(date +%s)
    case "$_u:$_now" in
      :*|*:|*[!0-9:]*) : ;; # Unknown deadline: keep the user's pause.
      *) if [ "$_now" -ge "$_u" ]; then
           # 用户已关闭拦截（disabled）时绝不能再自动恢复挂载；否则会出现
           # 「点了关闭，过一会儿又自己打开」（用户反馈）。
           if [ -f "$DATA/disabled" ]; then
             glog "临时暂停已到期，但拦截已关闭，未恢复"
           else
             glog "临时暂停到期，恢复拦截"
             if ! ADB_AUTOMATIC_RESUME=1 sh "$MODDIR/scripts/adblock.sh" unsuspend >/dev/null 2>&1; then
               # 恢复失败（例如挂载归属未知 / 应用排除前台状态未知）时状态没变，
               # 模块页描述还写着「X 分钟后自动恢复」会误导。同一个到期时间只刷新一次，
               # 避免每 60 秒都去数 17 万条规则更新描述。
               glog "临时暂停到期但恢复未确认，保留暂停状态"
               if [ "${_sus_desc_failed:-}" != "$_u" ]; then
                 sh "$MODDIR/scripts/adblock.sh" status-desc >/dev/null 2>&1
                 _sus_desc_failed=$_u
               fi
             else
               _sus_desc_failed=
             fi
           fi
         fi ;;
    esac
  fi
  # hosts 挂载看门狗：规则启用但没挂上（被别的模块抢挂 / 挂载丢失）就自动重挂
  mount_watchdog
  rule_heal
}

# 规则副本自愈：hosts.full 空了、但「已经下载过源」——说明是重建没跑完（被杀/断电），
# 不是用户没下规则。后台补一次，每开机周期最多一次，避免反复空转。
# 这是「升级后规则一直 0、必须手动一键修复」的最后一道保险。
rh_unknown() {
  if [ "${_rh_last_unknown:-}" != "$1" ]; then
    glog "规则自愈状态未知：$1，未启动重建"
    _rh_last_unknown=$1
  fi
  return 1
}
rule_heal() {
  for _rh_flag in disabled suspended paused; do
    if [ -L "$DATA/$_rh_flag" ] || { [ -e "$DATA/$_rh_flag" ] && [ ! -f "$DATA/$_rh_flag" ]; }; then
      rh_unknown '暂停或禁用标记状态未知'; return 1
    fi
    [ -f "$DATA/$_rh_flag" ] && return 0
  done
  # 旧请求标记不自动删除；有效标记本身不代表 worker 仍在运行。
  # service 与自愈使用共同预约锁，不能以永久存在的标记禁掉后续自愈。
  if [ -L "$DATA/rebuild.pending" ]; then rh_unknown '待处理标记状态未知'; return 1; fi
  if [ -e "$DATA/rebuild.pending" ]; then
    [ -f "$DATA/rebuild.pending" ] && [ -r "$DATA/rebuild.pending" ] || { rh_unknown '待处理标记状态未知'; return 1; }
    _rh_pending_size=$(stat -c %s "$DATA/rebuild.pending" 2>/dev/null) || _rh_pending_size=
    case "$_rh_pending_size" in ''|*[!0-9]*|???*) rh_unknown '待处理标记状态未知'; return 1 ;; esac
    [ "$_rh_pending_size" -le 64 ] || { rh_unknown '待处理标记状态未知'; return 1; }
    _rh_pending_value=$(awk 'NR==1 && ($0=="missing" || $0 ~ /^[0-9]+$/) && length($0)<=10 {v=$0;next} {bad=1} END{if(NR!=1 || bad)exit 1;print v}' "$DATA/rebuild.pending" 2>/dev/null) || { rh_unknown '待处理标记状态未知'; return 1; }
    if [ "$_rh_pending_value" != missing ]; then
      _rh_target_rev=$(awk '/^BUILDREV=[0-9]+$/ {n++;v=substr($0,10)} END {if(n!=1 || length(v)>10)exit 1;print v}' "$MODDIR/scripts/adblock.sh" 2>/dev/null) || { rh_unknown '规则版本不可确认'; return 1; }
      if awk -v p="$_rh_pending_value" -v t="$_rh_target_rev" 'BEGIN{exit !(p+0>t+0)}'; then rh_unknown '待处理请求来自较新版本'; return 1; fi
    fi
  fi
  [ -d "$DATA/build.lock" ] && return 0
  # 可搜索的数据目录中明确不存在副本，才作为零条；链接或不可读均为未知。
  if [ ! -d "$DATA" ] || [ ! -r "$DATA" ] || [ ! -x "$DATA" ] || [ -L "$DATA/hosts.full" ]; then
    rh_unknown '规则副本不可读'; return 1
  fi
  if [ ! -e "$DATA/hosts.full" ]; then
    _rf=0
  else
    if [ ! -f "$DATA/hosts.full" ] || [ ! -r "$DATA/hosts.full" ]; then
      rh_unknown '规则副本不可读'; return 1
    fi
    _rf=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _rh_count_rc=$?
    if [ "$_rh_count_rc" -gt 1 ]; then
      rh_unknown '规则计数失败'; return 1
    fi
    case "$_rf" in ''|*[!0-9]*) rh_unknown '规则计数无效'; return 1 ;; esac
  fi
  if [ "$_rf" -ge 10 ]; then _rh_last_unknown=; return 0; fi
  _has=0
  for _rh_dir in "$DATA/lists" "$DATA/local"; do
    [ ! -L "$_rh_dir" ] || { rh_unknown '规则来源目录不可确认'; return 1; }
    if [ -e "$_rh_dir" ] && { [ ! -d "$_rh_dir" ] || [ ! -r "$_rh_dir" ] || [ ! -x "$_rh_dir" ]; }; then
      rh_unknown '规则来源目录不可确认'; return 1
    fi
  done
  for _f in "$DATA"/lists/*.txt "$DATA"/local/*.txt; do
    [ -e "$_f" ] || [ -L "$_f" ] || continue
    [ ! -L "$_f" ] && [ -f "$_f" ] && [ -r "$_f" ] || { rh_unknown '规则来源文件不可确认'; return 1; }
    [ -s "$_f" ] && _has=1
  done
  if [ "$_has" != 1 ]; then _rh_last_unknown=; return 0; fi
  # 旧标记无法判断所属 boot 或 worker 状态，不迁移、不删除、不重试。
  if [ -e "$DATA/.autoheal.tried" ] || [ -L "$DATA/.autoheal.tried" ]; then
    rh_unknown '旧预约需人工核查'; return 1
  fi
  _rh_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  if ! printf '%s\n' "$_rh_boot" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'; then
    rh_unknown '无法读取 boot ID'; return 1
  fi
  _rh_last_unknown=
  _rh_marker=$DATA/.autoheal.tried.$_rh_boot
  if [ -e "$_rh_marker" ] || [ -L "$_rh_marker" ]; then return 0; fi
  if ! sh "$MODDIR/scripts/rebuild_gate.sh" claim >/dev/null 2>&1; then
    rh_unknown '本次启动已预约自动重建或状态未知'; return 1
  fi
  # 排他创建：并发调用只能有一个启动自愈；异常遗留标记不自动清除。
  if ! (umask 077; set -C; : > "$_rh_marker") 2>/dev/null; then
    glog "规则自愈失败：无法记录尝试，未启动重建"
    return 1
  fi
  glog "规则副本为空但已下载过源，尝试提交后台自愈重建（结果以重建日志为准）"
  _rh_ack=$(sh "$MODDIR/scripts/rebuild_ack.sh" prepare 2>/dev/null) || _rh_ack=
  if ! sh "$MODDIR/scripts/spawn.sh" "$DATA/rebuild.log" sh -c '
    D=${ADB_DATA:-/data/adb/ksu_adblock}
    if ! ADB_REBUILD_ACK_DIR="$2" ADB_NO_MOUNT=1 sh "$1/scripts/adblock.sh" rebuild >/dev/null 2>&1; then
      echo "autoheal: failed (rebuild)"
      exit 1
    fi
    if [ ! -r "$D/hosts.full" ]; then
      echo "autoheal: failed (rules unreadable)"
      exit 1
    fi
    n=$(grep -c "^0\.0\.0\.0" "$D/hosts.full" 2>/dev/null); rc=$?
    if [ "$rc" -gt 1 ]; then
      echo "autoheal: failed (rule count)"
      exit 1
    fi
    echo "autoheal: $n rules"
    case "$n" in *[!0-9]*|"") echo "autoheal: failed (rule count)"; exit 1 ;; esac
    if [ "$n" -lt 10 ]; then
      echo "autoheal: skipped (too few rules)"
    elif [ -e "$D/suspended" ] || [ -L "$D/suspended" ] || [ -e "$D/disabled" ] || [ -L "$D/disabled" ] || [ -e "$D/paused" ] || [ -L "$D/paused" ]; then
      echo "autoheal: skipped (inactive)"
    elif ! sh "$1/scripts/adblock.sh" mount >/dev/null 2>&1; then
      echo "autoheal: failed (mount)"
      exit 1
    else
      echo "autoheal: mounted"
      if ! sh "$1/scripts/adblock.sh" status-desc >/dev/null 2>&1; then
        echo "autoheal: failed (status update)"
        exit 1
      fi
    fi
  ' _ "$MODDIR" "$_rh_ack" 9<&- >/dev/null 2>&1; then
    glog "规则自愈失败：无法启动重建"
    return 1
  fi
}

# 挂载健康检查：只在「未禁用、未暂停」时管，避免和禁用/排除状态打架
mount_watchdog() {
  # 暂停、禁用或标记对象异常时都不能尝试重挂；不要每轮制造失败日志。
  for _mw_flag in disabled paused suspended; do
    [ -L "$DATA/$_mw_flag" ] && return 0
    [ -e "$DATA/$_mw_flag" ] && return 0
  done
  # 长度不同能确认当前视图与完整副本不一致，但长度相同不能证明一致。
  # 已有精确挂载的情况下，未知所有权不能靠不断重挂修复；同一差异只记录一次。
  if [ -f "$DATA/hosts.full" ] && [ ! -L "$DATA/hosts.full" ] && [ -r "$DATA/hosts.full" ] &&
     [ -f /system/etc/hosts ] && [ ! -L /system/etc/hosts ] && [ -r /system/etc/hosts ] &&
     [ -r /proc/self/mountinfo ] && awk '$5=="/system/etc/hosts" {found=1} END {exit !found}' /proc/self/mountinfo 2>/dev/null; then
    _mw_full=$(stat -c %s "$DATA/hosts.full" 2>/dev/null) || _mw_full=
    _mw_live=$(stat -c %s /system/etc/hosts 2>/dev/null) || _mw_live=
    case "$_mw_full:$_mw_live" in *[!0-9:]*|:*|*:) _mw_last_mismatch= ;;
      *) if [ "$_mw_full" != "$_mw_live" ]; then
           _mw_sig=$_mw_full:$_mw_live
           if [ "${_mw_last_mismatch:-}" != "$_mw_sig" ]; then
             glog '规则视图与完整副本长度不同；已有挂载归属未知，未自动替换'
             _mw_last_mismatch=$_mw_sig
           fi
           return 0
         fi
         _mw_last_mismatch= ;;
    esac
  else _mw_last_mismatch=; fi
  # getprop 在极简环境可能不存在，拿不到就当作已开机
  _bc=$(command -v getprop >/dev/null 2>&1 && getprop sys.boot_completed 2>/dev/null)
  [ -n "$_bc" ] && [ "$_bc" != "1" ] && return 0
  _ok=1
  head -n1 /system/etc/hosts 2>/dev/null | grep -q '^# ksu_adblock' || _ok=0
  grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null || _ok=0
  _cnt=$(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null)
  [ "${_cnt:-0}" -lt 10 ] && _ok=0
  if [ "$_ok" = 0 ]; then
    glog "挂载异常（规则 ${_cnt:-0} 条），自动重挂"
    sh "$MODDIR/scripts/adblock.sh" mount >/dev/null 2>&1
  fi
}

auto_update() {
  [ -f "$DATA/auto_update" ] || return 0
  _au_period=${P_UPD:-1}
  case "$_au_period" in *[!0-9]*|'') glog '自动更新间隔无效，未启动'; return 1 ;; esac
  [ "${#_au_period}" -le 10 ] || { glog '自动更新间隔无效，未启动'; return 1; }
  while [ "${_au_period#0}" != "$_au_period" ] && [ "$_au_period" != 0 ]; do _au_period=${_au_period#0}; done
  [ "$_au_period" = 0 ] && return 0                       # 省电档位允许关闭自动更新
  [ "$_au_period" -le 30 ] || { glog '自动更新间隔无效，未启动'; return 1; }
  _au_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  case "$_au_boot" in ''|*[!A-Fa-f0-9-]*) _au_boot=unknown ;; esac
  _au_lock=$DATA/auto-attempt.lock.$_au_boot
  # 并发守护仅允许一个预约；不清理不明所有者的遗留目录。
  (umask 077; mkdir "$_au_lock") 2>/dev/null || { glog '自动更新预约锁被占用或状态未知，未启动'; return 1; }
  _au_rc=0
  _au_now=$(date +%s 2>/dev/null)
  _au_last=$(cat "$DATA/last_auto_ts" 2>/dev/null)
  _au_attempt=$(cat "$DATA/last_auto_attempt" 2>/dev/null)
  _au_start=
  [ -n "$_au_last" ] || _au_start=$(cat "$DATA/auto_start_ts" 2>/dev/null)
  case "$_au_now" in ''|*[!0-9]*) _au_rc=1 ;; esac
  case "${_au_last:-0}" in *[!0-9]*) _au_rc=1 ;; esac
  case "${_au_attempt:-0}" in *[!0-9]*) _au_rc=1 ;; esac
  case "${_au_start:-0}" in *[!0-9]*) _au_rc=1 ;; esac
  case "$_au_now:$_au_last:$_au_attempt" in 0[0-9]*:*:*|*:0[0-9]*:*|*:*:0[0-9]*) _au_rc=1 ;; esac
  case "$_au_start" in 0[0-9]*) _au_rc=1 ;; esac
  [ "${#_au_now}" -le 10 ] && [ "${#_au_last}" -le 10 ] && [ "${#_au_attempt}" -le 10 ] && [ "${#_au_start}" -le 10 ] || _au_rc=1
  if [ "$_au_rc" = 0 ] && ! awk -v n="$_au_now" -v l="${_au_last:-0}" -v a="${_au_attempt:-0}" -v s="${_au_start:-0}" 'BEGIN{exit !(n<=2147483647 && l<=2147483647 && a<=2147483647 && s<=2147483647)}'; then _au_rc=1; fi
  if { [ -e "$DATA/last_auto_ts" ] || [ -L "$DATA/last_auto_ts" ]; } && [ -z "$_au_last" ]; then _au_rc=1; fi
  if { [ -e "$DATA/last_auto_attempt" ] || [ -L "$DATA/last_auto_attempt" ]; } && [ -z "$_au_attempt" ]; then _au_rc=1; fi
  if [ -z "$_au_last" ] && { [ -e "$DATA/auto_start_ts" ] || [ -L "$DATA/auto_start_ts" ]; } && [ -z "$_au_start" ]; then _au_rc=1; fi
  auto_store() {
    [ ! -d "$1" ] && [ ! -L "$1" ] || return 1
    _au_tmp=$(mktemp "$DATA/.auto-time.XXXXXXXX") || return 1
    if printf '%s\n' "$2" > "$_au_tmp" && mv -fT "$_au_tmp" "$1"; then return 0; fi
    rm -f "$_au_tmp"; return 1
  }
  if [ "$_au_rc" = 0 ]; then
    if [ -z "$_au_last" ] && [ -z "$_au_start" ]; then
      auto_store "$DATA/auto_start_ts" "$_au_now" || _au_rc=1
    else
      _au_base=${_au_last:-$_au_start}
      if [ "$_au_now" -ge "$_au_base" ] && [ $((_au_now - _au_base)) -ge $((_au_period * 86400)) ]; then
      # 下载任务可能失败、锁忙或无法启动；失败后至少等待一小时再尝试。
      if [ -e "$DATA/update.lock" ] || [ -L "$DATA/update.lock" ]; then :
      elif [ -n "$_au_attempt" ] && { [ "$_au_now" -lt "$_au_attempt" ] || [ $((_au_now - _au_attempt)) -lt 3600 ]; }; then :
      elif auto_store "$DATA/last_auto_attempt" "$_au_now"; then
        glog "请求自动更新规则（每 $_au_period 天；失败至少一小时后重试）"
        sh "$MODDIR/scripts/spawn.sh" /dev/null env ADB_UPDATE_LOG=1 ADB_AUTO_UPDATE=1 sh "$MODDIR/scripts/adblock.sh" update 9<&- >/dev/null 2>&1 || _au_rc=1
      else _au_rc=1; fi
      fi
    fi
  fi
  rmdir "$_au_lock" 2>/dev/null || { glog '自动更新预约锁未清除，请人工核查'; _au_rc=1; }
  [ "$_au_rc" = 0 ] || { glog '自动更新未启动或状态未知'; return 1; }
}

# 仅提交轻量只读快照，不等待 worker，也不把提交当成采集成功。
# guard 重启、系统时间回退或后台启动失败均可能导致快照过期；界面必须回读时间。
snapshot_tick() {
  _sn_now=$(date +%s 2>/dev/null) || return 0
  case "$_sn_now" in ''|*[!0-9]*|?????????????*) return 0 ;; esac
  if [ -n "${_sn_last:-}" ]; then
    if [ "$_sn_now" -lt "$_sn_last" ]; then _sn_last=$_sn_now; return 0; fi
    [ $((_sn_now - _sn_last)) -ge 300 ] || return 0
  fi
  _sn_last=$_sn_now
  sh "$MODDIR/scripts/spawn.sh" /dev/null sh "$MODDIR/scripts/snapshot.sh" refresh 9<&- >/dev/null 2>&1 || :
  # 应用清单是只读预览；两次包查询不保证原子性，也不作为写入依据。
  sh "$MODDIR/scripts/spawn.sh" /dev/null sh "$MODDIR/scripts/appsnapshot.sh" refresh 9<&- >/dev/null 2>&1 || :
  # 状态摘要同样仅供预览，内部锁避免与开机刷新并发。
  sh "$MODDIR/scripts/spawn.sh" /dev/null sh "$MODDIR/scripts/appstatus_snapshot.sh" refresh 9<&- >/dev/null 2>&1 || :
}

status_lines() {
  g=0; gd_alive && g=1; echo guard=$g
  fg=0; fg_alive && fg=1
  a=0; [ $fg = 1 ] && nonblank "$DATA/excluded_apps.txt" && a=1; echo appwatch=$a
  k=0; [ $fg = 1 ] && nonblank "$DATA/skip_apps.txt" && k=1; echo skip=$k
  l=0; lr_alive && l=1; echo learn=$l
  s=0; st_alive && s=1; echo stats=$s
}

case "$1" in
  daemon)
    # 已经有一个守护在跑就不重复启动（pid 文件里的进程必须确实是 guard.sh，见 alive）
    if gd_alive; then read -r gp < "$DATA/guard.pid"; [ "$gp" != "$$" ] && exit 0; fi
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim guard || exit 1
    trap : USR1                                          # 先装信号处理再写 pid（power.sh 凭 pid 发信号）
    migrate; echo $$ > "$DATA/guard.pid" || exit 1
    glog "守护进程启动"
    _sn_last=
    # 后台检查间隔按省电档位（P_GUARD）：低档位更省电，nap_i 可被 USR1 立即打断。
    # 定时暂停的到期时间如果落在本轮睡眠中间，就缩短本轮睡眠，避免晚到一个检查间隔。
    while true; do
      power_load; ensure_all; auto_update; snapshot_tick;
      _nap_secs=${P_GUARD:-60}
      if [ -f "$DATA/suspended" ]; then
        _nap_deadline=$(cat "$DATA/suspend.until" 2>/dev/null); _nap_now=$(date +%s)
        case "$_nap_deadline:$_nap_now" in
          :*|*:|*[!0-9:]*) : ;;
          *) _nap_left=$((_nap_deadline - _nap_now))
             if [ "$_nap_left" -gt 0 ] && [ "$_nap_left" -lt "$_nap_secs" ]; then _nap_secs=$_nap_left; fi ;;
        esac
      fi
      nap_i "$_nap_secs"
    done ;;
  ensure)
    migrate; ensure_all
    if ! gd_alive; then glog "启动：守护进程"; spawn "$MODDIR/scripts/guard.sh" daemon; fi
    if [ $spawned = 1 ]; then i=0; while [ $i -lt 8 ]; do sleep 0.2 2>/dev/null || sleep 1; i=$((i+1)); fg_alive && break; nonblank "$DATA/excluded_apps.txt" || nonblank "$DATA/skip_apps.txt" || break; done; fi
    status_lines ;;
  status) status_lines ;;
  log) tail -n 8 "$GLOG" 2>/dev/null; echo ---; tail -n 8 "$DATA/daemon.log" 2>/dev/null ;;
  stop)
    # 卸载专用：核对命令行后停止本模块的守护与 worker，不再拉起。
    for _d in guard fgwatch learn stats observe appwatch; do
      kill_tree "$_d.sh"
    done
    echo stopped ;;
  *) echo "usage: guard.sh daemon|ensure|status|log|stop" ;;
esac
