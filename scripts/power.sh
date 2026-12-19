#!/system/bin/sh
# 省电模式：读取 / 设置后台刷新频率。设置后立即通知各后台进程生效，无需重启。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
mkdir -p "$DATA"
. "$MODDIR/scripts/powerlib.sh"

emit_conf() {
  echo "mode=$PW_MODE" || return 1
  [ -z "$C_GUARD" ] || echo "c_guard=$C_GUARD" || return 1
  [ -z "$C_STATS" ] || echo "c_stats=$C_STATS" || return 1
  [ -z "$C_LEARN" ] || echo "c_learn=$C_LEARN" || return 1
  [ -z "$C_RESCAN_H" ] || echo "c_rescan_h=$C_RESCAN_H" || return 1
  [ -z "$C_CHARGE" ] || echo "c_charge=$C_CHARGE" || return 1
  [ -z "$C_TRIES" ] || echo "c_tries=$C_TRIES" || return 1
  [ -z "$C_UI" ] || echo "c_ui=$C_UI" || return 1
  [ -z "$C_UPD" ] || echo "c_upd=$C_UPD" || return 1
  return 0
}
write_conf() {
  _pw_tmp=$(mktemp "$PW_CONF.XXXXXX") || return 1
  emit_conf > "$_pw_tmp" && mv -fT "$_pw_tmp" "$PW_CONF" && return 0
  rm -f "$_pw_tmp"
  return 1
}
# PID 文件可能过期；只对由 sh 执行目标脚本的非僵尸进程发信号。
# 检查与 kill 并非原子操作，PID 仍可能在两者之间复用。
notify_pid() {
  _np_name=$1; _np_file=$DATA/$_np_name.pid
  [ -f "$_np_file" ] || return 0
  read -r _np_pid < "$_np_file" 2>/dev/null || return 0
  case $_np_pid in ''|*[!0-9]*|0*) return 0 ;; esac
  [ -r "/proc/$_np_pid/stat" ] || return 0
  read -r _np_stat < "/proc/$_np_pid/stat" 2>/dev/null || return 0
  case $_np_stat in *') '*) _np_stat=${_np_stat##*) } ;; *) return 0 ;; esac
  case ${_np_stat%% *} in R|S|D|T|t|W|P|I) ;; *) return 0 ;; esac
  [ -r "/proc/$_np_pid/cmdline" ] || return 0
  tr '\000' '\n' < "/proc/$_np_pid/cmdline" 2>/dev/null | awk -v script="$MODDIR/scripts/$_np_name.sh" '
    NR == 1 { shell = ($0 == "sh" || $0 ~ /\/sh$/) }
    NR == 2 { if (shell && $0 == script) found = 1; exit }
    END { exit !found }
  ' || return 0
  # 旧版本进程可能未设置 USR1 处理器，不能向其发送默认可能终止的信号。
  _np_usr1=$(awk '$1=="SigCgt:" && $2 ~ /^[0-9A-Fa-f]+$/ && length($2)>=3 {print substr($2,length($2)-2,1); exit}' "/proc/$_np_pid/status" 2>/dev/null)
  case "$_np_usr1" in 2|3|6|7|a|b|e|f|A|B|E|F) ;; *) return 0 ;; esac
  kill -USR1 "$_np_pid" 2>/dev/null || :
}
# 只通知已验证身份且已注册 USR1 处理器的进程；不在此触发可能误杀旧 PID 的重启流程。
notify() {
  for n in guard stats learn; do
    notify_pid "$n"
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
      adaptive|performance|balanced|saver|ultra) power_load; PW_MODE=$2; write_conf || { echo error; exit 1; }; notify; echo ok ;;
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
    PW_MODE=custom; write_conf || { echo error; exit 1; }; notify; echo ok ;;
  reset) rm -f "$PW_CONF" || { echo error; exit 1; }; notify; echo ok ;;
  apply) notify; echo ok ;;
  *) echo "usage: power.sh get|set_mode <m>|set_custom k=v…|reset|apply" ;;
esac
