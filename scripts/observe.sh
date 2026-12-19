#!/system/bin/sh
# 实时 DNS / TLS SNI 域名观察
#   被动 AF_PACKET 抓包，只观察不接管：不改 DNS、不加 iptables、不装证书。
#   采集组件来自 XGuard v0.8.7（作者 Xuan）的 bin/<abi>/xguard-monitor，未做任何修改。
#   看不到的情况：加密 DNS(DoH/DoT)、ECH、QUIC、乱序分段、缓存命中、已被 hosts 提前拦掉的请求。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
PIDF=$DATA/observe.pid
IDENT=$DATA/observe.identity
SNAP=$DATA/observe.json
ERR=$DATA/observe.err
EN=$DATA/observe.enable
LOCK=$DATA/observe.lock

# 不猜测陈旧锁的所有者：进程异常退出后须人工核查并清理，避免杀错或重复启动。
lock() {
  mkdir -p "$DATA" || return 1
  if ! mkdir "$LOCK" 2>/dev/null; then
    echo 'fail: 观察器操作正在进行或锁需人工核查' >&2
    return 1
  fi
  LOCK_SAFE=1
  trap '[ "$LOCK_SAFE" = 1 ] && rmdir "$LOCK" 2>/dev/null' EXIT
  # 被中断时不清锁：可能正处于启动/记账之间。
  trap 'LOCK_SAFE=0; exit 1' HUP INT TERM
}

abi=$(getprop ro.product.cpu.abi 2>/dev/null)
case "$abi" in arm64-v8a|armeabi-v7a|x86|x86_64) ;; *)
  case "$(uname -m)" in
    aarch64) abi=arm64-v8a ;;
    arm*)    abi=armeabi-v7a ;;
    x86_64)  abi=x86_64 ;;
    i?86)    abi=x86 ;;
    *)       abi= ;;
  esac ;;
esac
BIN=$MODDIR/bin/$abi/xguard-monitor

process_identity() {
  # Linux stat 字段 22（启动时刻），结合 boot_id 防止 PID 重用。
  start_time=$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)
  boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  case "$start_time" in ''|*[!0-9]*) return 1 ;; esac
  [ -n "$boot_id" ] || return 1
  [ "$(readlink "/proc/$pid/exe" 2>/dev/null)" = "$BIN" ] || return 1
  identity="$pid $boot_id $start_time"
}

alive() {
  pid=$(cat "$PIDF" 2>/dev/null)
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  process_identity || return 1
  [ "$(cat "$IDENT" 2>/dev/null)" = "$identity" ]
}

other_monitor() {
  # 遗留的额外进程身份未知，绝不猜测并终止；也不能声称已全部停止。
  for proc in /proc/[0-9]*; do
    [ "${proc##*/}" = "${1:-}" ] && continue
    [ "$(readlink "$proc/exe" 2>/dev/null)" = "$BIN" ] && return 0
  done
  return 1
}

start() {
  [ -f "$EN" ] || { echo disabled; return 0; }
  [ -n "$abi" ] && [ -x "$BIN" ] || { echo "缺少 $abi 的采集组件（本机架构不支持）" > "$ERR"; echo fail; return 1; }
  if [ -e "$PIDF" ]; then
    if alive; then
      other_monitor "$pid" && { echo 'fail: 发现额外观察器，请人工核查' >&2; return 1; }
      echo already; return 0
    fi
    echo 'fail: PID 文件无法验证，请人工核查' >&2
    return 1
  fi
  other_monitor && { echo 'fail: 存在未登记观察器，请人工核查' >&2; return 1; }
  mkdir -p "$DATA"
  rm -f "$ERR"
  LOCK_SAFE=0
  nohup "$BIN" -output "$SNAP" -hosts "$MODDIR/system/etc/hosts" </dev/null >"$ERR" 2>&1 &
  echo $! > "$PIDF" || { echo 'fail: 无法保存 PID，请人工核查进程' >&2; return 1; }
  n=0
  while [ "$n" -lt 25 ]; do
    pid=$(cat "$PIDF" 2>/dev/null)
    if process_identity; then
      if printf '%s\n' "$identity" > "$IDENT.tmp.$$" && mv -f "$IDENT.tmp.$$" "$IDENT"; then
        LOCK_SAFE=1
        echo ok; return 0
      fi
      echo 'fail: 无法保存进程身份，请人工核查' >&2
      return 1
    fi
    sleep 0.2; n=$((n+1))
  done
  LOCK_SAFE=1 # PID 已记录；后续操作必须验证身份，否则失败并保留它。
  [ -s "$ERR" ] || echo '采集组件未能启动（检查 Root 权限 / SELinux 日志）' > "$ERR"
  echo fail
  return 1
}

stop() {
  if [ ! -e "$PIDF" ]; then
    other_monitor && { echo 'fail: 存在未登记观察器，请人工核查' >&2; return 1; }
    echo ok; return 0
  fi
  alive || { echo 'fail: PID 文件无法验证，请人工核查' >&2; return 1; }
  other_monitor "$pid" && { echo 'fail: 发现额外观察器，请人工核查' >&2; return 1; }
  alive || { echo 'fail: PID 身份发生变化，请人工核查' >&2; return 1; }
  kill "$pid" 2>/dev/null || { echo 'fail: 无法停止观察器' >&2; return 1; }
  n=0
  while kill -0 "$pid" 2>/dev/null; do
    # 已退出的僵尸不再运行，也不能再接收信号。
    state=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
    [ "$state" = Z ] && break
    if ! alive; then
      state=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
      [ "$state" = Z ] && break
      kill -0 "$pid" 2>/dev/null || break
      echo 'fail: PID 身份发生变化，请人工核查' >&2; return 1
    fi
    [ "$n" -lt 25 ] || { echo 'fail: 观察器未退出' >&2; return 1; }
    sleep 0.2; n=$((n+1))
  done
  rm -f "$PIDF" "$IDENT" || { echo 'fail: 无法清理 PID 文件' >&2; return 1; }
  echo ok
}

case "$1" in
  start)  lock || exit 1; start ;;
  bootstart) lock || exit 1; [ -f "$EN" ] || { echo disabled; exit 0; }; start ;;
  stop)   lock || exit 1; stop ;;
  enable) lock || exit 1; touch "$EN" || exit 1; start ;;
  disable) lock || exit 1; rm -f "$EN" || exit 1; stop ;;
  clear)  if : > "$SNAP" 2>/dev/null; then echo ok; else echo fail >&2; exit 1; fi ;;
  status)
    if alive; then
      if other_monitor "$pid"; then echo running=unknown; else echo running=1; fi
    elif [ -e "$PIDF" ] || other_monitor; then echo running=unknown
    else echo running=0; fi
    if [ -f "$EN" ]; then echo enabled=1; else echo enabled=0; fi
    if [ -n "$abi" ] && [ -x "$BIN" ]; then echo binary=1; else echo binary=0; fi
    echo abi=${abi:-unknown}
    e=$(head -c 300 "$ERR" 2>/dev/null | tr '\n' ' ')
    echo error=${e:-}
    if [ -s "$SNAP" ]; then
      echo observed=$(grep -o '"domain"' "$SNAP" 2>/dev/null | wc -l | tr -d ' ')
    else
      echo observed=0
    fi
    ;;
  json)
    if [ -s "$SNAP" ]; then cat "$SNAP"; else echo '{"items":[],"observed":0,"packets":0}'; fi ;;
  top)
    # 输出「域名|是否命中规则」按出现次数排序
    [ -s "$SNAP" ] || exit 0
    grep -o '"domain":"[^"]*"[^}]*' "$SNAP" 2>/dev/null | head -400 |
      sed 's/"domain":"//' | awk -F'"' '{d=$1; b=($0 ~ /"rule_blocked":true/)?"1":"0"; print d"|"b}' |
      sort | uniq -c | sort -rn | head -n "${2:-20}" | awk '{print $2"|"$1}'
    ;;
  *) echo "usage: observe.sh start|bootstart|stop|enable|disable|clear|status|json|top [数量]" ;;
esac
