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
mkdir -p "$SCAN"; touch "$LEARNED" "$MON"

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

scan_pkg() {
  pkg=$1; raw=$SCAN/$pkg.raw; : > "$raw"
  if [ -n "$UNZIP" ]; then
    for apk in $(apk_paths "$pkg"); do
      $UNZIP -p "$apk" 'classes*.dex' 'assets/*' 2>/dev/null | head -c 157286400 | tokens >> "$raw"
    done
  fi
  d=$APPROOT/$pkg
  if [ -d "$d" ]; then
    find "$d" -type f -size -4096k 2>/dev/null | head -400 | while IFS= read -r f; do cat "$f" 2>/dev/null; done | head -c 157286400 | tokens >> "$raw"
  fi
  sort -u "$raw" | classify | sort -u > "$SCAN/$pkg.txt"; rm -f "$raw"
  touch "$SCAN/$pkg.stamp"
  total=$(cnt . "$SCAN/$pkg.txt"); added=0
  # 默认关闭：需要用户在界面里手动勾选「自动拦截高置信广告域名」才启用
  if [ -f $DATA/auto_learn_on ]; then
    new=$($AWK -F'|' -v H="$HOSTS" -v L="$LEARNED" 'FILENAME==H{split($0,h," ");b[h[2]]=1;next} FILENAME==L{l[$1]=1;next} $2=="s" && !($1 in b) && !($1 in l){print $1}' "$HOSTS" "$LEARNED" "$SCAN/$pkg.txt")
    if [ -n "$new" ]; then printf '%s\n' $new >> "$LEARNED"; added=$(printf '%s\n' $new | grep -c .); fi
  fi
  echo "$total|$added"
}

need_scan() {
  st=$SCAN/$1.stamp; [ -f "$st" ] || return 0
  [ -n "$(find "$st" -mmin +59 2>/dev/null)" ] || return 1      # 距上次扫描不足 1 小时则跳过
  for apk in $(apk_paths "$1"); do [ "$apk" -nt "$st" ] && return 0; done
  d=$APPROOT/$1; [ -d "$d" ] && [ -n "$(find "$d" -type f -newer "$st" 2>/dev/null | head -1)" ] && return 0
  return 1
}

# pid 文件里的进程活着、而且确实是 learn.sh，才算「已经在跑」（重启后旧 pid 可能是别的进程）
learn_running() {
  [ -f $DATA/learn.pid ] || return 1
  read -r p < $DATA/learn.pid 2>/dev/null; [ -n "$p" ] || return 1
  kill -0 "$p" 2>/dev/null && grep -qa /learn.sh "/proc/$p/cmdline" 2>/dev/null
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

case "$1" in
  scanall)
    echo "开始扫描所选应用…"; changed=0
    # 模式里的 | 必须加引号：mksh（手机上的 sh）把不带引号的 | 当成「或」，
    # 结果整串原样返回，[ 整串 -gt 0 ] 报错 → 学到新域名后一直不会重新生成规则
    for pkg in $(cat "$MON"); do
      printf '%s … ' "$pkg"; r=$(scan_pkg "$pkg"); echo "候选 ${r%%"|"*} 个，新增拦截 ${r#*"|"} 个"
      [ "${r#*"|"}" -gt 0 ] 2>/dev/null && changed=1
    done
    [ $changed = 1 ] && $AB rebuild >/dev/null 2>&1
    date '+%F %T' > $DATA/last_scan
    echo "已学习域名总数：$(cnt . "$LEARNED")"; echo DONE ;;
  daemon)
    # 省电：扫描要解包 APK + 遍历 /data/data，很吃 CPU。
    # 间隔与「仅充电时扫描」都按省电档位（P_LEARN / P_CHARGE），低档位更省电。
    trap : USR1
    echo $$ > $DATA/learn.pid; nap_i 90
    while true; do
      power_load
      # 仅充电时扫描：放电直接睡，等下次醒来再判断（nap_i 可被 USR1 打断）
      if [ "${P_CHARGE:-1}" = 1 ]; then
        case "$(cat /sys/class/power_supply/battery/status 2>/dev/null)" in
          Discharging|"Not charging") nap_i "${P_LEARN:-3600}"; continue ;;
        esac
      fi
      changed=0
      for pkg in $(cat "$MON" 2>/dev/null); do
        if need_scan "$pkg"; then
          # scan_pkg 是本脚本内的函数，直接调用；
          # 降优先级靠 apply 启动整个守护时用 nice（见下面 apply 分支）
          r=$(scan_pkg "$pkg")
          [ "${r#*"|"}" -gt 0 ] 2>/dev/null && changed=1
        fi
      done
      [ "$changed" = 1 ] && $AB rebuild >/dev/null 2>&1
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
    [ -f $DATA/auto_learn_on ] && echo auto=1 || echo auto=0
    echo learned=$(cnt . "$LEARNED"); echo monitored=$(cnt . "$MON")
    echo scanned=$(cat $DATA/last_scan 2>/dev/null || echo never)
    [ -n "$UNZIP" ] && echo unzip=1 || echo unzip=0 ;;
  auto) if [ "$2" = 1 ]; then touch $DATA/auto_learn_on; else rm -f $DATA/auto_learn_on; fi ;;
  candidates)
    for pkg in $(cat "$MON"); do [ -f "$SCAN/$pkg.txt" ] && sed "s/\$/|$pkg/" "$SCAN/$pkg.txt"; done | \
      $AWK -F'|' -v H="$HOSTS" -v L="$LEARNED" 'FILENAME==H{split($0,h," ");b[h[2]]=1;next} FILENAME==L{l[$1]=1;next}
        { st=($1 in l)?"learned":(($1 in b)?"blocked":"new"); print $1 "|" $2 "|" st "|" $3 }' "$HOSTS" "$LEARNED" - ;;
  learnall) # 批量拦截：$2 = s（仅高置信，默认）| all（含疑似）；只重建一次
    lvl=${2:-s}; n=0
    for d in $(sh "$SELF" candidates | $AWK -F'|' -v L="$lvl" '$3=="new" && (L=="all" || $2=="s"){print $1}' | sort -u); do
      case "$d" in ''|*[!a-z0-9.-]*) continue;; esac
      grep -qx "$d" "$LEARNED" || { echo "$d" >> "$LEARNED"; n=$((n+1)); }
    done
    [ "$n" -gt 0 ] && $AB rebuild >/dev/null 2>&1
    echo added=$n ;;
  unlearnall) : > "$LEARNED"; printf '' > "$DATA/learn.undo"; $AB rebuild >/dev/null 2>&1; echo ok ;;
  undo)  # 撤销最近一次「拦截/撤销」操作（只回退一步）
    [ -s "$DATA/learn.undo" ] || { echo "nothing"; exit 0; }
    _act=$(sed -n '1p' "$DATA/learn.undo"); _dom=$(sed -n '2p' "$DATA/learn.undo")
    case "$_dom" in ''|*[!a-z0-9.-]*) rm -f "$DATA/learn.undo"; echo "nothing"; exit 0;; esac
    if [ "$_act" = "learn" ]; then
      grep -vx "$_dom" "$LEARNED" > "$LEARNED.n"; cat "$LEARNED.n" > "$LEARNED"; rm -f "$LEARNED.n"
      rm -f "$DATA/learn.undo"; $AB rebuild >/dev/null 2>&1; echo "undone=$_dom"
    elif [ "$_act" = "unlearn" ]; then
      grep -qx "$_dom" "$LEARNED" || echo "$_dom" >> "$LEARNED"
      rm -f "$DATA/learn.undo"; $AB rebuild >/dev/null 2>&1; echo "undone=$_dom"
    else
      rm -f "$DATA/learn.undo"; echo "nothing"
    fi ;;
  learn)
    case "$2" in ''|*[!a-z0-9.-]*) echo bad; exit 0;; esac
    grep -qx "$2" "$LEARNED" || echo "$2" >> "$LEARNED"
    printf 'learn\n%s\n' "$2" > "$DATA/learn.undo"
    $AB rebuild >/dev/null 2>&1; echo ok ;;
  unlearn)
    case "$2" in ''|*[!a-z0-9.-]*) echo bad; exit 0;; esac
    grep -vx "$2" "$LEARNED" > "$LEARNED.new"; cat "$LEARNED.new" > "$LEARNED"; rm -f "$LEARNED.new"
    printf 'unlearn\n%s\n' "$2" > "$DATA/learn.undo"
    $AB rebuild >/dev/null 2>&1; echo ok ;;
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
