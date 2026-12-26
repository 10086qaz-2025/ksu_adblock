#!/system/bin/sh
# 应用广告监控：扫描所选应用（安装包代码、assets、应用数据/缓存）里出现的主机名，
# 识别广告域名并自动学习（加入 learned.txt，随规则一起拦截）。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
HOSTS=${ADB_HOSTS:-$MODDIR/system/etc/hosts}
APPROOT=${APP_ROOT:-/data/data}
SCAN=$DATA/scan; LEARNED=$DATA/learned.txt; MON=$DATA/monitor_apps.txt
AB="sh $MODDIR/scripts/adblock.sh"
. "$MODDIR/scripts/powerlib.sh"
export LC_ALL=C
[ ! -L "$DATA" ] && [ ! -L "$SCAN" ] || exit 1
mkdir -p "$SCAN" || exit 1
for _learn_file in "$LEARNED" "$MON"; do
  [ ! -L "$_learn_file" ] && { [ ! -e "$_learn_file" ] || [ -f "$_learn_file" ]; } || exit 1
  if [ ! -e "$_learn_file" ]; then (umask 077; set -C; : > "$_learn_file") || exit 1; fi
done

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BB=$p && break; done
[ -z "$BB" ] && BB=$(command -v busybox 2>/dev/null)
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi
UNZIP=
if command -v unzip >/dev/null 2>&1; then UNZIP=unzip
elif [ -n "$BB" ] && $BB --list 2>/dev/null | grep -qx unzip; then UNZIP="$BB unzip"; fi

cnt() { n=$(grep -c "$1" "$2" 2>/dev/null); echo ${n:-0}; }
apk_paths() { if [ -n "$TEST_APK" ]; then echo "$TEST_APK"; else pm path "$1" 2>/dev/null | sed 's/^package://'; fi; }

# 从二进制流中提取形如域名的字符串，并过滤掉 Java 包名等噪声
tokens() {
  tr -c 'A-Za-z0-9.-' '\n' | grep -E '^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$' | tr 'A-Z' 'a-z' | $AWK '
  BEGIN{ n=split("com net org cn io tv cc co me xyz top vip app info biz site online club link live shop store tech dev ai cloud fun pro mobi asia ws to in us uk de fr jp kr ru hk tw sg id vn th my br mx ca au nl se ch pw ly gg gl ink wang ltd red ren kim work run buzz icu cyou", t, " "); for(i=1;i<=n;i++) tld[t[i]]=1 }
  { if (length($0)<5 || length($0)>80) next
    k=split($0,a,"."); if (!(a[k] in tld)) next
    if ($0 ~ /^(com|org|net|io|android|androidx|java|javax|kotlin|kotlinx|okhttp3|dalvik)\./) next
    print }'
}
# 分级：s = 高置信广告域名；w = 统计/追踪类（仅供手动选择）
classify() {
  $AWK '
  { d=$0
    if (d ~ /(^|[.-])(ads?|adx|adv|adserver|adservice|adsmogo|adsense|adsystem|advert|advertising|admob|doubleclick|gdt|pangle|pangolin|pgdt|mobads|applovin|unityads|vungle|chartboost|adcolony|mopub|inmobi|startapp|tapjoy|supersonicads|ironsrc|mintegral|criteo|taboola|outbrain|adnxs|bidswitch|openx|pubmatic|rubicon)[0-9]*([.-]|$)/) print d "|s"
    else if (d ~ /(^|[.-])(splash|banner|interstitial|rewarded|analytics|tracking|tracker|track|stats?|statistic|metrics?|telemetry|beacon|applog|crash|sentry|bugly|umeng|jpush|getui|talkingdata|appsflyer|adjust|mmstat|cnzz)[0-9]*([.-]|$)/) print d "|w" }'
}

scan_pkg() (
  pkg=$1; _candidate=$SCAN/$pkg.txt; _stamp=$SCAN/$pkg.stamp
  for _target in "$_candidate" "$_stamp"; do
    [ ! -L "$_target" ] && { [ ! -e "$_target" ] || [ -f "$_target" ]; } || return 1
  done
  work=$(umask 077; mktemp -d "$SCAN/.package.XXXXXXXX") || return 1
  trap 'rm -f "$work/raw" "$work/sorted" "$work/classified" "$work/candidates" "$work/stamp"; rmdir "$work" 2>/dev/null || :' EXIT
  trap 'exit 1' HUP INT TERM
  raw=$work/raw; : > "$raw" || return 1
  if [ -n "$UNZIP" ]; then
    for apk in $(apk_paths "$pkg"); do
      $UNZIP -p "$apk" 'classes*.dex' 'assets/*' 2>/dev/null | head -c 157286400 | tokens >> "$raw" || return 1
    done
  fi
  d=$APPROOT/$pkg
  if [ -d "$d" ]; then
    find "$d" -type f -size -4096k 2>/dev/null | head -400 | while IFS= read -r f; do cat "$f" 2>/dev/null; done | head -c 157286400 | tokens >> "$raw" || return 1
  fi
  sort -u "$raw" > "$work/sorted" && classify < "$work/sorted" > "$work/classified" &&
    sort -u "$work/classified" > "$work/candidates" && : > "$work/stamp" || return 1
  [ ! -L "$_candidate" ] && [ ! -L "$_stamp" ] && mv -fT "$work/candidates" "$_candidate" && mv -fT "$work/stamp" "$_stamp" || return 1
  total=$(cnt . "$_candidate"); added=0
  # 默认关闭：需要用户在界面里手动勾选「自动拦截高置信广告域名」才启用
  if [ -f $DATA/auto_learn_on ]; then
    new=$($AWK -F'|' -v H="$HOSTS" -v L="$LEARNED" 'FILENAME==H{split($0,h," ");b[h[2]]=1;next} FILENAME==L{l[$1]=1;next} $2=="s" && !($1 in b) && !($1 in l){print $1}' "$HOSTS" "$LEARNED" "$_candidate") || return 1
    if [ -n "$new" ]; then
      [ -f "$LEARNED" ] && [ ! -L "$LEARNED" ] && cat "$LEARNED" > "$_scan_lock/value" &&
        printf '%s\n' "$new" >> "$_scan_lock/value" && mv -fT "$_scan_lock/value" "$LEARNED" || return 1
      added=$(printf '%s\n' "$new" | grep -c .)
    fi
  fi
  echo "$total|$added"
)

need_scan() {
  st=$SCAN/$1.stamp; [ -f "$st" ] || return 0
  [ -n "$(find "$st" -mmin +59 2>/dev/null)" ] || return 1      # 距上次扫描不足 1 小时则跳过
  for apk in $(apk_paths "$1"); do [ "$apk" -nt "$st" ] && return 0; done
  d=$APPROOT/$1; [ -d "$d" ] && [ -n "$(find "$d" -type f -newer "$st" 2>/dev/null | head -1)" ] && return 0
  return 1
}

# pid 文件里的进程活着、而且确实是 learn.sh，才算「已经在跑」（重启后旧 pid 可能是别的进程）
learn_running() {
  if [ -f "$DATA/learn.pid" ]; then
    read -r p < "$DATA/learn.pid" 2>/dev/null; [ -n "$p" ] || p=
    kill -0 "$p" 2>/dev/null && grep -qa /learn.sh "/proc/$p/cmdline" 2>/dev/null && return 0
  fi
  # pid 文件被软重启/升级清掉时，旧守护可能仍在运行（并占着 daemon 锁）：
  # 命令行唯一匹配才恢复记录；没有辅助函数或无法确认就保持未知。
  [ -f "$MODDIR/scripts/daemon_lock.sh" ] || return 1
  . "$MODDIR/scripts/daemon_lock.sh" 2>/dev/null || return 1
  p=$(daemon_pid_find "$MODDIR/scripts/learn.sh" daemon) || return 1
  daemon_pid_write "$DATA/learn.pid" "$p" || return 1
  return 0
}
# 发信号前先核对命令行：pid 文件可能是上一轮开机留下的，那个 pid 现在是别的进程，不能杀
stop_daemon() {
  if learn_running; then
    read -r p < $DATA/learn.pid
    # 手机上的 sh（mksh）收到 TERM 不会马上退出，要等正在跑的前台命令结束才处理。
    # 应用监控绝大部分时间在 sleep（放电时 30 分钟、扫完 1 小时），只杀 shell 自己的话，
    # 旧守护还会再挂最多一小时；「保存并扫描」每点一次又起一个新的，于是同时有好几个。
    # 所以把它当前的子进程（sleep / 扫描命令）一起结束，shell 随后就退出
    kill -TERM "$p" 2>/dev/null; pkill -TERM -P "$p" 2>/dev/null
  fi
  rm -f $DATA/learn.pid
}

scan_claim() {
  _scan_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
  printf '%s\n' "$_scan_boot" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || return 1
  _scan_lock=$DATA/.learn-scan.$_scan_boot
  (umask 077; mkdir "$_scan_lock") 2>/dev/null || return 1
  trap 'rm -f "$_scan_lock/value"; rmdir "$_scan_lock" 2>/dev/null || :' EXIT
  trap 'exit 1' HUP INT TERM
}

learn_rebuild() {
  _lr_out=$($AB rebuild 2>&1) || { echo 'apply-unconfirmed=1'; return 4; }
  case "$_lr_out" in *apply-deferred*) echo 'apply-unconfirmed=1'; return 4 ;; esac
}
learn_remove() {
  grep -vxF -- "$1" "$LEARNED" > "$_scan_lock/value"; _remove_rc=$?
  [ "$_remove_rc" -le 1 ] && mv -fT "$_scan_lock/value" "$LEARNED"
}
learn_append() {
  grep -qxF -- "$1" "$LEARNED"; _add_rc=$?
  case "$_add_rc" in 0) return 0 ;; 1) : ;; *) return 1 ;; esac
  cat "$LEARNED" > "$_scan_lock/value" && printf '%s\n' "$1" >> "$_scan_lock/value" && mv -fT "$_scan_lock/value" "$LEARNED"
}
learn_undo_record() {
  _undo=$DATA/learn.undo
  [ ! -L "$_undo" ] && { [ ! -e "$_undo" ] || [ -f "$_undo" ]; } || return 1
  printf '%s\n%s\n' "$1" "$2" > "$_scan_lock/value" && mv -fT "$_scan_lock/value" "$_undo"
}

# Validate before using names as paths; one malformed line must not trigger
# a partial scan over an unintended directory or replace its result file.
scan_selection() {
  [ -f "$MON" ] && [ ! -L "$MON" ] && [ -r "$MON" ] || return 1
  LC_ALL=C $AWK '
    /^[[:space:]]*$/ {next}
    length($0)>255 || $0 !~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/ {bad=1; next}
    !seen[$0]++ {print}
    END {if(bad || NR>10000)exit 1}' "$MON"
}

scan_batch() (
  scan_claim || { echo '扫描任务已在运行或状态未知，未重复提交'; exit 2; }
  _selection=$(scan_selection) || { echo '监控名单读取失败或内容无效，未扫描'; exit 1; }
  [ -n "$_selection" ] || { echo '没有已保存的监控应用，未扫描'; exit 1; }
  changed=0
  for pkg in $_selection; do
    if [ "$1" = auto ]; then need_scan "$pkg" || continue; fi
    r=$(scan_pkg "$pkg") || { echo '扫描未完成，请检查候选文件'; exit 1; }
    # mksh treats an unquoted | in a pattern as alternation, not a delimiter.
    case "$r" in *'|'*) total=${r%%"|"*}; added=${r#*"|"} ;; *) echo '扫描结果格式异常'; exit 1 ;; esac
    case "$total:$added" in *[!0-9:]*|:*|*:) exit 1 ;; esac
    [ "$1" = auto ] || printf '%s … 候选 %s 个，新增学习 %s 个\n' "$pkg" "$total" "$added"
    [ "$added" -gt 0 ] 2>/dev/null && changed=1
  done
  if [ "$changed" = 1 ]; then
    _built=$($AB rebuild 2>&1) || { echo '学习记录已保存，但规则生成或挂载未完成'; exit 4; }
    case "$_built" in *apply-deferred*) echo '学习记录已保存，当前未应用新规则'; exit 4 ;; esac
  fi
  if [ "$1" != auto ]; then
    [ ! -L "$DATA/last_scan" ] && { [ ! -e "$DATA/last_scan" ] || [ -f "$DATA/last_scan" ]; } &&
      date '+%F %T' > "$_scan_lock/value" && mv -fT "$_scan_lock/value" "$DATA/last_scan" || exit 1
    echo "已学习域名总数：$(cnt . "$LEARNED")"
  fi
  exit 0
)

case "$1" in
  learn|unlearn|learnall|unlearnall|undo|clear|clearall)
    scan_claim || { echo 'learn-busy: 扫描或学习操作正在进行，未修改记录'; exit 2; } ;;
esac

case "$1" in
  scanall)
    scan_batch manual ;;
  daemon)
    if learn_running; then exit 0; fi
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim learn || exit 1
    # 省电：扫描要解包 APK + 遍历 /data/data，很吃 CPU。
    # 间隔与「仅充电时扫描」都按省电档位（P_LEARN / P_CHARGE），低档位更省电。
    trap : USR1
    echo $$ > "$DATA/learn.pid" || exit 1
    nap_i 90
    while true; do
      power_load
      # 仅充电时扫描：放电直接睡，等下次醒来再判断（nap_i 可被 USR1 打断）
      if [ "${P_CHARGE:-1}" = 1 ]; then
        case "$(cat /sys/class/power_supply/battery/status 2>/dev/null)" in
          Discharging|"Not charging") nap_i "${P_LEARN:-3600}"; continue ;;
        esac
      fi
      scan_batch auto
      nap_i "${P_LEARN:-3600}"
    done ;;
  apply)
    stop_daemon
    # 整个扫描进程以最低优先级运行，避免抢前台 CPU
    if command -v nice >/dev/null 2>&1; then
      nohup nice -n 19 sh "$SELF" daemon >/dev/null 2>&1 </dev/null &
    else
      nohup sh "$SELF" daemon >/dev/null 2>&1 </dev/null &
    fi
    echo ok ;;
  stop)    stop_daemon; echo ok ;;
  status)
    if learn_running; then echo daemon=1; else echo daemon=0; fi
    if [ -L "$DATA/auto_learn_on" ] || { [ -e "$DATA/auto_learn_on" ] && [ ! -f "$DATA/auto_learn_on" ]; }; then echo auto=unknown
    elif [ -f "$DATA/auto_learn_on" ]; then echo auto=1
    else echo auto=0; fi
    echo learned=$(cnt . "$LEARNED"); echo monitored=$(cnt . "$MON")
    echo scanned=$(cat $DATA/last_scan 2>/dev/null || echo never)
    [ -n "$UNZIP" ] && echo unzip=1 || echo unzip=0 ;;
  auto)
    _auto_marker=$DATA/auto_learn_on
    [ "$#" = 2 ] || { echo 'invalid-auto-setting'; exit 2; }
    case "$2" in 0|1) : ;; *) echo 'invalid-auto-setting'; exit 2 ;; esac
    [ ! -L "$_auto_marker" ] && { [ ! -e "$_auto_marker" ] || [ -f "$_auto_marker" ]; } || { echo 'invalid-auto-marker'; exit 1; }
    if [ "$2" = 1 ]; then touch "$_auto_marker" || exit 1; else rm -f "$_auto_marker" || exit 1; fi ;;
  candidates)
    _candidate_pkgs=$(scan_selection) || exit 1
    for pkg in $_candidate_pkgs; do [ ! -L "$SCAN/$pkg.txt" ] && [ -f "$SCAN/$pkg.txt" ] && sed "s/\$/|$pkg/" "$SCAN/$pkg.txt"; done | \
      $AWK -F'|' -v H="$HOSTS" -v L="$LEARNED" 'FILENAME==H{split($0,h," ");b[h[2]]=1;next} FILENAME==L{l[$1]=1;next}
        { st=($1 in l)?"learned":(($1 in b)?"blocked":"new"); print $1 "|" $2 "|" st "|" $3 }' "$HOSTS" "$LEARNED" - ;;
  learnall) # 批量拦截：$2 = s（仅高置信，默认）| all（含疑似）；只重建一次
    lvl=${2:-s}; n=0
    _candidates=$(sh "$SELF" candidates) || exit 1
    _domains=$($AWK -F'|' -v L="$lvl" '$3=="new" && (L=="all" || $2=="s") && !seen[$1]++ {print $1}' <<__LEARN_CANDIDATES__
$_candidates
__LEARN_CANDIDATES__
    ) || exit 1
    for d in $_domains; do
      case "$d" in ''|*[!a-z0-9.-]*) continue;; esac
      grep -qxF -- "$d" "$LEARNED" || { learn_append "$d" || exit 1; n=$((n+1)); }
    done
    echo added=$n
    if [ "$n" -gt 0 ]; then learn_rebuild || exit $?; fi ;;
  unlearnall)
    learn_undo_record '' '' || exit 1
    : > "$_scan_lock/value" && mv -fT "$_scan_lock/value" "$LEARNED" || exit 1
    learn_rebuild || exit $?; echo ok ;;
  undo)  # 撤销最近一次「拦截/撤销」操作（只回退一步）
    [ ! -L "$DATA/learn.undo" ] || exit 1
    [ -s "$DATA/learn.undo" ] || { echo "nothing"; exit 0; }
    _act=$(sed -n '1p' "$DATA/learn.undo"); _dom=$(sed -n '2p' "$DATA/learn.undo")
    case "$_dom" in ''|*[!a-z0-9.-]*) echo "nothing"; exit 0;; esac
    if [ "$_act" = "learn" ]; then
      learn_remove "$_dom" || exit 1
    elif [ "$_act" = "unlearn" ]; then
      learn_append "$_dom" || exit 1
    else
      echo "nothing"; exit 0
    fi
    rm -f "$DATA/learn.undo" || exit 1
    echo "undone=$_dom"
    learn_rebuild || exit $? ;;
  learn)
    case "$2" in ''|*[!a-z0-9.-]*) echo bad; exit 1;; esac
    grep -qxF -- "$2" "$LEARNED" && { echo unchanged; exit 0; }
    learn_append "$2" && learn_undo_record learn "$2" || exit 1
    learn_rebuild || exit $?; echo ok ;;
  unlearn)
    case "$2" in ''|*[!a-z0-9.-]*) echo bad; exit 1;; esac
    grep -qxF -- "$2" "$LEARNED"; _present=$?
    case "$_present" in 0) : ;; 1) echo unchanged; exit 0 ;; *) exit 1 ;; esac
    learn_remove "$2" && learn_undo_record unlearn "$2" || exit 1
    learn_rebuild || exit $?; echo ok ;;
  clear)
    # 清空扫描结果：候选文件、学到的域名、扫描时间戳
    # 用户把「应用广告监控」的开关全部关掉并保存时调用，界面下方的结果跟着消失
    rm -f "$SCAN"/*.txt "$SCAN"/*.raw "$SCAN"/*.stamp 2>/dev/null
    : > "$LEARNED"
    rm -f $DATA/last_scan
    echo ok ;;
  clearall)
    # 先保存可恢复副本，再停止守护；重建成功前不能删除扫描结果。
    backup=$DATA/learn-clearall-backup.$$
    mkdir "$backup" || { echo 'clearall-fail: backup' >&2; exit 1; }
    cp -p "$LEARNED" "$backup/learned.txt" && cp -p "$MON" "$backup/monitor_apps.txt" || {
      echo "clearall-fail: backup retained at $backup" >&2; exit 1;
    }
    # 先让 guard 看到空列表，避免停止后又立即启动守护。
    : > "$MON" || { echo "clearall-fail: monitor write; backup at $backup" >&2; exit 1; }
    if learn_running; then
      read -r p < "$DATA/learn.pid"
      kill -TERM "$p" 2>/dev/null || { echo "clearall-fail: stop; backup at $backup" >&2; exit 1; }
      pkill -TERM -P "$p" 2>/dev/null || :
      i=0
      while learn_running && [ "$i" -lt 20 ]; do sleep 0.1; i=$((i+1)); done
      if learn_running; then echo "clearall-fail: daemon still running; backup at $backup" >&2; exit 1; fi
    fi
    rm -f "$DATA/learn.pid" || { echo "clearall-fail: pid; backup at $backup" >&2; exit 1; }
    if ! : > "$LEARNED" || ! $AB rebuild; then
      # 不能用旧快照覆盖其他界面同时写入的新数据；保留备份供人工核查。
      echo "clearall-fail: rebuild or state write; backup at $backup (state may be partially cleared)" >&2
      exit 1
    fi
    rm -f "$SCAN"/*.txt "$SCAN"/*.raw "$SCAN"/*.stamp "$DATA/last_scan" || {
      echo "clearall-fail: scan cleanup; backup at $backup" >&2; exit 1;
    }
    rm -f "$backup/learned.txt" "$backup/monitor_apps.txt" && rmdir "$backup" || {
      echo "clearall-fail: backup cleanup at $backup" >&2; exit 1;
    }
    echo ok ;;
  *) echo "usage: learn.sh scanall|apply|stop|status|auto|candidates|learn|unlearn|clear|clearall|learnall|unlearnall|undo" ;;
esac
