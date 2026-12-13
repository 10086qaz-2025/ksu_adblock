#!/system/bin/sh
# 省电模式：读取 / 设置后台刷新频率。设置后立即通知各后台进程生效，无需重启。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
mkdir -p "$DATA"
. "$MODDIR/scripts/powerlib.sh"

write_conf() {
  { echo "mode=$PW_MODE"
    [ -n "$C_GUARD" ] && echo "c_guard=$C_GUARD";       [ -n "$C_STATS" ] && echo "c_stats=$C_STATS"
    [ -n "$C_LEARN" ] && echo "c_learn=$C_LEARN";       [ -n "$C_RESCAN_H" ] && echo "c_rescan_h=$C_RESCAN_H"
    [ -n "$C_CHARGE" ] && echo "c_charge=$C_CHARGE";     [ -n "$C_TRIES" ] && echo "c_tries=$C_TRIES"
    [ -n "$C_UI" ] && echo "c_ui=$C_UI";                 [ -n "$C_UPD" ] && echo "c_upd=$C_UPD"
    :   # 保证整组命令以成功状态结束，否则后面的保存步骤会被跳过
  } > "$PW_CONF.t" && cat "$PW_CONF.t" > "$PW_CONF"; rm -f "$PW_CONF.t"
}
# 先确保后台进程是当前版本（旧版本进程不认识 USR1 信号），再通知它们重新读取配置
notify() {
  sh "$MODDIR/scripts/guard.sh" ensure >/dev/null 2>&1; sleep 1
  for n in guard stats learn; do
    f=$DATA/$n.pid; [ -f "$f" ] || continue; read -r p < "$f" 2>/dev/null; [ -n "$p" ] && kill -USR1 "$p" 2>/dev/null
  done
}
rng() { pw_num "$2" && [ "$2" -ge "$3" ] && [ "$2" -le "$4" ]; } # 名称 值 下限 上限

case "$1" in
  get)
    power_load
    echo mode=$PW_MODE; echo eff=$PW_EFF; echo battery=$PW_BAT; echo charging=$PW_CHG
    echo guard=$P_GUARD; echo stats=$P_STATS; echo learn=$P_LEARN; echo rescan_h=$P_RESCAN_H
    echo charge_only=$P_CHARGE; echo tries=$P_TRIES; echo ui_poll=$P_UI; echo upd_days=$P_UPD ;;
  set_mode)
    case "$2" in
      adaptive|performance|balanced|saver|ultra) power_load; PW_MODE=$2; write_conf; notify; echo ok ;;
      *) echo bad ;;
    esac ;;
  set_custom) # 用法：set_custom guard=60 stats=300 learn=3600 rescan_h=12 charge=1 tries=5 ui=30 upd=1
    shift; power_load
    C_GUARD=${C_GUARD:-$P_GUARD}; C_STATS=${C_STATS:-$P_STATS}; C_LEARN=${C_LEARN:-$P_LEARN}; C_RESCAN_H=${C_RESCAN_H:-$P_RESCAN_H}
    C_CHARGE=${C_CHARGE:-$P_CHARGE}; C_TRIES=${C_TRIES:-$P_TRIES}; C_UI=${C_UI:-$P_UI}; C_UPD=${C_UPD:-$P_UPD}
    for a in "$@"; do
      k=${a%%=*}; v=${a#*=}
      case $k in
        guard)    rng x "$v" 15 1800     || { echo bad; exit 0; }; C_GUARD=$v ;;
        stats)    rng x "$v" 60 86400    || { echo bad; exit 0; }; C_STATS=$v ;;
        learn)    rng x "$v" 600 604800  || { echo bad; exit 0; }; C_LEARN=$v ;;
        rescan_h) rng x "$v" 1 720       || { echo bad; exit 0; }; C_RESCAN_H=$v ;;
        charge)   rng x "$v" 0 1         || { echo bad; exit 0; }; C_CHARGE=$v ;;
        tries)    rng x "$v" 1 5         || { echo bad; exit 0; }; C_TRIES=$v ;;
        ui)       rng x "$v" 10 600      || { echo bad; exit 0; }; C_UI=$v ;;
        upd)      rng x "$v" 0 30        || { echo bad; exit 0; }; C_UPD=$v ;;
        *) echo bad; exit 0 ;;
      esac
    done
    PW_MODE=custom; write_conf; notify; echo ok ;;
  reset) rm -f "$PW_CONF"; notify; echo ok ;;
  apply) notify; echo ok ;;
  *) echo "usage: power.sh get|set_mode <m>|set_custom k=v…|reset|apply" ;;
esac
