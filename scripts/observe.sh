#!/system/bin/sh
# 实时 DNS / TLS SNI 域名观察
#   被动 AF_PACKET 抓包，只观察不接管：不改 DNS、不加 iptables、不装证书。
#   采集组件来自 XGuard v0.8.7（作者 Xuan）的 bin/<abi>/xguard-monitor，未做任何修改。
#   看不到的情况：加密 DNS(DoH/DoT)、ECH、QUIC、乱序分段、缓存命中、已被 hosts 提前拦掉的请求。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
PIDF=$DATA/observe.pid
SNAP=$DATA/observe.json
ERR=$DATA/observe.err
EN=$DATA/observe.enable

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

alive() {
  pid=$(cat "$PIDF" 2>/dev/null)
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null || return 1
  case "$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)" in *xguard-monitor*) return 0 ;; esac
  return 1
}

start() {
  [ -f "$EN" ] || { echo disabled; return 0; }
  [ -n "$abi" ] && [ -x "$BIN" ] || { echo "缺少 $abi 的采集组件（本机架构不支持）" > "$ERR"; echo fail; return 1; }
  alive && { echo already; return 0; }
  mkdir -p "$DATA"
  rm -f "$ERR"
  nohup "$BIN" -output "$SNAP" -hosts "$MODDIR/system/etc/hosts" </dev/null >"$ERR" 2>&1 &
  echo $! > "$PIDF"
  n=0
  while [ "$n" -lt 25 ]; do
    alive && { echo ok; return 0; }
    sleep 0.2; n=$((n+1))
  done
  [ -s "$ERR" ] || echo '采集组件未能启动（检查 Root 权限 / SELinux 日志）' > "$ERR"
  echo fail
  return 1
}

stop() {
  if alive; then kill "$pid" 2>/dev/null; fi
  rm -f "$PIDF"
  echo ok
}

case "$1" in
  start)  start ;;
  stop)   stop ;;
  enable) touch "$EN"; start ;;
  disable) rm -f "$EN"; stop ;;
  clear)  : > "$SNAP" 2>/dev/null; echo ok ;;
  status)
    if alive; then echo running=1; else echo running=0; fi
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
  *) echo "usage: observe.sh start|stop|enable|disable|clear|status|json|top [数量]" ;;
esac
