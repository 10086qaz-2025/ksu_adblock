# 省电模式参数库：被 guard / stats / learn / skip / power 引用（需先定义 DATA）。
# 全部使用 shell 内建命令，读取配置时不创建子进程。
PW_CONF=$DATA/power.conf
PW_PS=${PW_PS:-/sys/class/power_supply/battery}

power_defaults() { # 档位 → P_* 参数
  case $1 in
    performance) P_GUARD=30;  P_STATS=120;  P_LEARN=1800;  P_RESCAN_H=6;   P_CHARGE=0; P_TRIES=5; P_UI=15;  P_UPD=1 ;;
    saver)       P_GUARD=180; P_STATS=900;  P_LEARN=21600; P_RESCAN_H=48;  P_CHARGE=1; P_TRIES=3; P_UI=60;  P_UPD=3 ;;
    ultra)       P_GUARD=600; P_STATS=3600; P_LEARN=86400; P_RESCAN_H=168; P_CHARGE=1; P_TRIES=2; P_UI=120; P_UPD=7 ;;
    *)           P_GUARD=60;  P_STATS=300;  P_LEARN=3600;  P_RESCAN_H=12;  P_CHARGE=1; P_TRIES=5; P_UI=30;  P_UPD=1 ;;
  esac
}
pw_num() { case $1 in ''|*[!0-9]*) return 1;; esac; return 0; }

power_load() {
  PW_MODE=adaptive; C_GUARD=; C_STATS=; C_LEARN=; C_RESCAN_H=; C_CHARGE=; C_TRIES=; C_UI=; C_UPD=
  if [ -r "$PW_CONF" ]; then
    while IFS='=' read -r k v; do
      case $k in
        mode) PW_MODE=$v;; c_guard) C_GUARD=$v;; c_stats) C_STATS=$v;; c_learn) C_LEARN=$v;;
        c_rescan_h) C_RESCAN_H=$v;; c_charge) C_CHARGE=$v;; c_tries) C_TRIES=$v;; c_ui) C_UI=$v;; c_upd) C_UPD=$v;;
      esac
    done < "$PW_CONF"
  fi
  PW_BAT=100; PW_CHG=0
  # mksh 对不存在的文件 read 会打到 stderr 且 2>/dev/null 吞不掉，先判存在再读
  if [ -r "$PW_PS/capacity" ]; then read -r PW_BAT < "$PW_PS/capacity"; fi; pw_num "$PW_BAT" || PW_BAT=100
  if [ -r "$PW_PS/status" ]; then read -r pw_st < "$PW_PS/status"; case $pw_st in Charging|Full) PW_CHG=1;; esac; fi
  case $PW_MODE in
    adaptive)  # 充电或电量 ≥50% → 均衡；30–49% → 省电；<30% → 极省电
      if [ $PW_CHG = 1 ] || [ "$PW_BAT" -ge 50 ]; then PW_EFF=balanced; elif [ "$PW_BAT" -ge 30 ]; then PW_EFF=saver; else PW_EFF=ultra; fi ;;
    performance|balanced|saver|ultra) PW_EFF=$PW_MODE ;;
    custom) PW_EFF=custom ;;
    *) PW_MODE=adaptive; PW_EFF=balanced ;;
  esac
  if [ "$PW_EFF" = custom ]; then power_defaults balanced; else power_defaults "$PW_EFF"; fi
  if [ "$PW_EFF" = custom ]; then
    pw_num "$C_GUARD" && P_GUARD=$C_GUARD;      pw_num "$C_STATS" && P_STATS=$C_STATS
    pw_num "$C_LEARN" && P_LEARN=$C_LEARN;      pw_num "$C_RESCAN_H" && P_RESCAN_H=$C_RESCAN_H
    pw_num "$C_CHARGE" && P_CHARGE=$C_CHARGE;   pw_num "$C_TRIES" && P_TRIES=$C_TRIES
    pw_num "$C_UI" && P_UI=$C_UI;               pw_num "$C_UPD" && P_UPD=$C_UPD
  fi
}
# 可被信号打断的睡眠：改设置后 power.sh 发 USR1，守护进程立刻醒来按新频率运行
nap_i() { sleep "$1" 9<&- & PW_SP=$!; wait "$PW_SP" 2>/dev/null; kill "$PW_SP" 2>/dev/null; }
