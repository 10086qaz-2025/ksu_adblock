#!/system/bin/sh
# Gives excluded apps an unfiltered hosts file inside their own mount namespace.
DATA=/data/adb/ksu_adblock
EX=$DATA/excluded_apps.txt
CLEAN=$DATA/hosts.clean
PIDF=$DATA/appwatch.pid
echo $$ > $PIDF

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi
if command -v nsenter >/dev/null 2>&1; then NSE=nsenter
elif [ -n "$BB" ] && $BB nsenter --help >/dev/null 2>&1; then NSE="$BB nsenter"
elif toybox nsenter --help >/dev/null 2>&1; then NSE="toybox nsenter"
else
  # 没有 nsenter 只是「按 App 排除」用不了，不该让整个模块失效
  echo "nsenter 不可用，应用排除功能停用（其他功能不受影响）" > "$DATA/appwatch.err" 2>/dev/null
  exit 0
fi

# Never touch the init / zygote namespaces (would affect every app)
protected() {
  p="$(readlink /proc/1/ns/mnt)"
  for z in $(pidof zygote zygote64 webview_zygote 2>/dev/null); do p="$p $(readlink /proc/$z/ns/mnt)"; done
  echo "$p"
}

handled=""
while true; do
  # 排除列表为空时无事可做，长间隔等待，避免无谓唤醒
  if [ ! -s "$EX" ] || [ -f $DATA/disabled ] || [ ! -f "$CLEAN" ]; then handled=""; sleep 60; continue; fi
  uids=$($AWK 'NR==FNR{p[$1]=1;next} ($1 in p){printf " %s u0_a%d", $2, $2-10000}' "$EX" /data/system/packages.list)
  [ -z "$uids" ] && { sleep 30; continue; }
  pids=$(ps -A -o PID,UID 2>/dev/null | $AWK -v u="$uids " 'NR>1 && index(u, " " $2 " ")>0 || NR>1 && index(u, " " $2 "u")>0 {print $1}')
  bad=$(protected); now=""
  for pid in $pids; do
    [ -d /proc/$pid ] || continue
    key="$pid:$(stat -c %Y /proc/$pid 2>/dev/null)"
    case "$handled" in *" $key "*) now="$now $key "; continue;; esac
    ns=$(readlink /proc/$pid/ns/mnt)
    case " $bad " in *" $ns "*) continue;; esac   # not specialized yet, retry later
    $NSE -t $pid -m -- mount -o bind "$CLEAN" /system/etc/hosts >/dev/null 2>&1
    now="$now $key "
  done
  handled="$now"
  # 3 秒太密：每轮都全量 ps -A + readlink，有明显耗电。
  # 8 秒足够及时（App 冷启动后 8 秒内挂上排除），唤醒次数降 60%。
  sleep 8
done
