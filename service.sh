#!/system/bin/sh
# 开机脚本
# 架构（移植自 v2.5）：常驻守护统一交给 guard.sh 管理——按需启动、挂掉自动拉起、
# 顺带执行每日自动更新；本脚本只做一次性的开机动作，不再自己起一堆 while 循环。
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock
if [ -L "$DATA" ] || [ ! -d "$DATA" ]; then echo 'service: 数据目录状态未知，未启动自动服务' >&2; exit 1; fi
_data_meta=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || _data_meta=
case "$_data_meta" in
  0:[0-7][0145][0145]) : ;;
  *)
    # 目录权限比旧版更宽（常见 0775/0777）时不能直接退出：否则整个开机
    # 挂载和守护都会被跳过。尝试收回组/其他用户写权限；仍不满足则保留
    # 一条警告继续启动，不因此拒绝挂载 hosts。
    _data_uid=${_data_meta%%:*}; _data_mode=${_data_meta#*:}
    if [ "$_data_uid" = 0 ] && [ -n "$_data_mode" ]; then
      chmod go-w "$DATA" 2>/dev/null
      _data_meta=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || _data_meta=
    fi
    case "$_data_meta" in
      0:[0-7][0145][0145]) : ;;
      *) echo 'service: 数据目录权限较宽，继续启动但建议收紧' >&2 ;;
    esac ;;
esac
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
if ! sh "$MODDIR/post-fs-data.sh" reset >/dev/null 2>&1; then
  echo 'service: 启动安全计数状态未知，未覆盖旧数据' >&2
fi
# 旧版开机无条件删全部 PID 文件：软重启/升级时旧 worker 还在跑并占着 daemon 锁，
# 新 worker 抢不到锁退出且不会重写 PID，状态页于是永远显示「没在跑」，
# 暂停到期也没人恢复（实机反馈）。现在逐个核对：只有「还是那个脚本的活进程」
# 才保留记录；记录缺失/失效才删除。不是普通文件（符号链接/目录）保留并警告，不擅删。
# 只读 /proc 判断，不向任何进程发信号。
_pid_keep() { # <pid 数字> <脚本绝对路径>
  _pk_pid=$1; _pk_path=$2
  case "$_pk_pid" in ''|*[!0-9]*) return 1 ;; esac
  [ -r "/proc/$_pk_pid/cmdline" ] || return 1
  _pk_stat=; { IFS= read -r _pk_stat < "/proc/$_pk_pid/stat"; } 2>/dev/null || return 1
  _pk_stat=${_pk_stat##*) }; set -f; set -- $_pk_stat; set +f
  case "${1:-}" in Z|X|'') return 1 ;; esac
  tr '\000' '\n' < "/proc/$_pk_pid/cmdline" 2>/dev/null | grep -qxF -e "$_pk_path"
}
for _n in guard fgwatch learn stats skip appwatch observe; do
  _f=$DATA/$_n.pid
  if [ -L "$_f" ] || { [ -e "$_f" ] && [ ! -f "$_f" ]; }; then
    echo "service: $_n.pid 不是普通文件，保留未处理" >&2
    continue
  fi
  [ -f "$_f" ] || continue
  _p=; IFS= read -r _p < "$_f" 2>/dev/null || _p=
  if _pid_keep "$_p" "$MODDIR/scripts/$_n.sh"; then
    continue
  fi
  rm -f "$_f" 2>/dev/null || echo "service: 无法清理失效的 $_n.pid" >&2
done
# 旧预约可能属于仍在运行的 worker；不删除，也不凭文件名猜测归属。

# 上次开机若停在「应用排除暂停」状态（paused 且没有 suspended），恢复完整规则；
# 低检测模式与禁用/暂停一样，不自动恢复 hosts 挂载。
# 用户主动的定时暂停必须跨重启保持到期：此时不能 resume，也不能在下面重新 mount。
if [ ! -L "$DATA/paused" ] && [ -f "$DATA/paused" ] && [ ! -e "$DATA/suspended" ] && [ ! -L "$DATA/suspended" ] && [ ! -e "$DATA/lowdetect" ] && [ ! -L "$DATA/lowdetect" ]; then
  ADB_AUTOMATIC_RESUME=1 sh "$MODDIR/scripts/adblock.sh" resume >/dev/null 2>&1
fi

# 尝试挂载 hosts；发现归属不明的现存挂载时不自动卸载或覆盖。
# 注意：挂载会让 /proc/mounts 出现 /system/etc/hosts 的一条 bind，部分 App（银行/游戏反作弊/
# 环境检测）看到就拒绝启动或报「检测到挂载」。这是 hosts 类模块的固有代价，不是本模块的故障；
# 遇到这类 App 可尝试在首页关闭拦截；挂载归属不明时关闭可能无法完成，需核查状态。
# ---- 顺序很重要：先补齐规则副本，再挂载 ----
# v3.9.96 及以前是「先 mount、后台再 rebuild」，而那个后台是裸 `( … ) &` 子 shell，
# 会跟着 service.sh 一起被系统杀掉。结果重建从没跑完、hosts.full 一直是空的、
# 模块自带的 hosts 也还是 3 行模板 —— 界面就显示「规则 0 条」，
# 必须手动点「一键修复」才恢复（用户反复反馈的那个现象）。
claim_auto_rebuild() {
  if sh "$MODDIR/scripts/rebuild_gate.sh" claim >/dev/null 2>&1; then return 0; fi
  echo 'rebuild: 自动重建已有预约或状态未知，未重复启动；可在界面手动检查' >&2
  return 1
}
rule_count() {
  _cf=$1
  [ ! -L "$_cf" ] || return 1
  if [ ! -e "$_cf" ]; then
    _parent=${_cf%/*}
    [ -d "$_parent" ] && [ -r "$_parent" ] && [ -x "$_parent" ] || return 1
    echo 0; return 0
  fi
  [ -f "$_cf" ] && [ -r "$_cf" ] || return 1
  _cn=$(grep -c '^0\.0\.0\.0' "$_cf" 2>/dev/null); _crc=$?
  [ "$_crc" -le 1 ] || return 1
  case "$_cn" in ''|*[!0-9]*|?????????*) return 1 ;; esac
  echo "$_cn"
}
_pending_state=none; _pending_value=
if [ -L "$DATA/rebuild.pending" ]; then _pending_state=unknown
elif [ -e "$DATA/rebuild.pending" ]; then
  if [ ! -f "$DATA/rebuild.pending" ] || [ ! -r "$DATA/rebuild.pending" ]; then _pending_state=unknown
  else
    _ps=$(stat -c %s "$DATA/rebuild.pending" 2>/dev/null) || _ps=
    case "$_ps" in ''|*[!0-9]*|???*) _pending_state=unknown ;;
      *) if [ "$_ps" -gt 64 ]; then _pending_state=unknown
         else
           _pending_value=$(awk 'NR==1 && ($0=="missing" || $0 ~ /^[0-9]+$/) && length($0)<=10 {v=$0;next} {bad=1} END{if(NR!=1 || bad)exit 1; print v}' "$DATA/rebuild.pending" 2>/dev/null) && _pending_state=valid || _pending_state=unknown
         fi ;;
    esac
  fi
fi
if [ "$_pending_state" = unknown ]; then
  echo 'rebuild: 待处理标记状态未知，已保留并跳过自动操作' >&2
  _SKIP_MOUNT=1; _REBUILD_FAILED=1
elif [ "$_pending_state" = valid ]; then
  _pending_inactive=0
  for _pending_flag in disabled suspended paused lowdetect; do
    if [ -e "$DATA/$_pending_flag" ] || [ -L "$DATA/$_pending_flag" ]; then _pending_inactive=1; fi
  done
  _target_rev=$(awk '/^BUILDREV=[0-9]+$/ {n++;v=substr($0,10)} END {if(n!=1 || length(v)>10)exit 1; print v}' "$MODDIR/scripts/adblock.sh" 2>/dev/null) || _target_rev=
  _pending_future=0
  if [ -n "$_target_rev" ] && [ "$_pending_value" != missing ] && awk -v p="$_pending_value" -v t="$_target_rev" 'BEGIN {exit !(p+0>t+0)}'; then _pending_future=1; fi
  if [ "$_pending_inactive" = 1 ]; then
    echo 'rebuild: 暂停、禁用或状态未知，保留待处理请求' >&2
    _SKIP_MOUNT=1
  elif [ -z "$_target_rev" ] || [ "$_pending_future" = 1 ]; then
    echo 'rebuild: 规则版本不可确认或请求来自较新版本，已保留并跳过' >&2
    _SKIP_MOUNT=1; _REBUILD_FAILED=1
  elif ! _cnt0=$(rule_count "$DATA/hosts.full"); then
    echo 'rebuild: 完整规则副本不可确认，未启动自动重建' >&2
    _SKIP_MOUNT=1; _REBUILD_FAILED=1
  elif [ "$_cnt0" -lt 10 ]; then
    # 副本是空的：这一步同步做，因为挂载要等它。已下载过源的话十几秒内完成。
    if claim_auto_rebuild; then
      if ( ADB_UPGRADE_RULES=1 ADB_NO_MOUNT=1 sh "$MODDIR/scripts/adblock.sh" rebuild ) >/dev/null 2>&1; then
        _REBUILD_OK=1
      else
        _REBUILD_FAILED=1
      fi
    else
      # 可能有其他自动任务刚获得预约；不猜测结果，也不重复挂载。
      _REBUILD_FAILED=1; _SKIP_MOUNT=1
    fi
    _cnt1=$(rule_count "$DATA/hosts.full") || { _cnt1=; _SKIP_MOUNT=1; }
  else
    _pending_satisfied=0
    if [ -L "$DATA/build.rev" ] || { [ -e "$DATA/build.rev" ] && { [ ! -f "$DATA/build.rev" ] || [ ! -r "$DATA/build.rev" ]; }; }; then
      _SKIP_MOUNT=1; _REBUILD_FAILED=1
    elif [ -f "$DATA/build.rev" ]; then
      _rev=$(awk 'NR==1 && $0 ~ /^[0-9]+$/ && length($0)<=10 {v=$0;next} {bad=1} END{if(NR!=1 || bad)exit 1; print v}' "$DATA/build.rev" 2>/dev/null) || { _rev=; _SKIP_MOUNT=1; _REBUILD_FAILED=1; }
      if [ -n "$_rev" ] && [ "$_rev" = "$_target_rev" ]; then
        if [ "$_pending_value" = missing ] || awk -v p="$_pending_value" -v t="$_target_rev" 'BEGIN {exit !(p+0<=t+0)}'; then _pending_satisfied=1; fi
      fi
    fi
    if [ "$_pending_satisfied" = 1 ]; then
      # 旧标记本身并不证明归属，不删除；规则版本已满足，不再重复重建。
      _REBUILD_OK=1; _cnt1=$_cnt0
    elif [ "${_SKIP_MOUNT:-0}" != 1 ]; then
    # 重建完成后才尝试挂载，避免先挂旧 inode 导致新规则无法安全替换。
    # ACK is optional evidence of entering rebuild, never proof of success.
    if claim_auto_rebuild; then
      _ack_dir=$(sh "$MODDIR/scripts/rebuild_ack.sh" prepare 2>/dev/null) || {
        _ack_dir=; echo 'rebuild: entry acknowledgement unavailable (unknown)' >&2
      }
      sh "$MODDIR/scripts/spawn.sh" "$DATA/rebuild.log" sh -c '
      D=${ADB_DATA:-/data/adb/ksu_adblock}
      if ! ADB_UPGRADE_RULES=1 ADB_REBUILD_ACK_DIR="$2" ADB_NO_MOUNT=1 sh "$1/scripts/adblock.sh" rebuild >/dev/null 2>&1; then
        [ -z "$2" ] || [ -f "$2/entered" ] || echo "rebuild: entry acknowledgement unknown"
        echo "rebuild: failed, pending retained"
        exit 1
      fi
      [ -z "$2" ] || [ -f "$2/entered" ] || echo "rebuild: entry acknowledgement unknown"
      if [ -L "$D/hosts.full" ] || [ ! -f "$D/hosts.full" ] || [ ! -r "$D/hosts.full" ]; then
        echo "rebuild: rule count unknown"; exit 1
      fi
      n=$(grep -c "^0\.0\.0\.0" "$D/hosts.full" 2>/dev/null); rc=$?
      case "$n" in *[!0-9]*|""|?????????*) echo "rebuild: rule count unknown"; exit 1 ;; esac
      [ "$rc" -le 1 ] || { echo "rebuild: rule count unknown"; exit 1; }
      echo "rebuild: $n rules"
      if [ "$n" -ge 10 ]; then
        if [ ! -e "$D/suspended" ] && [ ! -L "$D/suspended" ] && [ ! -e "$D/disabled" ] && [ ! -L "$D/disabled" ] && [ ! -e "$D/paused" ] && [ ! -L "$D/paused" ] && [ ! -e "$D/lowdetect" ] && [ ! -L "$D/lowdetect" ]; then
          if sh "$1/scripts/adblock.sh" mount >/dev/null 2>&1; then
            echo "rebuild: mounted; pending marker preserved"
          else
            echo "rebuild: mount failed, pending retained"
          fi
        else
          echo "rebuild: mount skipped (disabled or paused), pending retained"
        fi
        sh "$1/scripts/adblock.sh" status-desc >/dev/null 2>&1
      fi
      ' _ "$MODDIR" "$_ack_dir" >/dev/null 2>&1
    fi
    # 旧副本已经挂上了，下面不再重复挂
    _SKIP_MOUNT=1
    fi
  fi
fi
if [ "${_SKIP_MOUNT:-0}" != 1 ]; then
  if [ ! -e "$DATA/disabled" ] && [ ! -L "$DATA/disabled" ] && [ ! -e "$DATA/suspended" ] && [ ! -L "$DATA/suspended" ] && [ ! -e "$DATA/lowdetect" ] && [ ! -L "$DATA/lowdetect" ]; then
    # 最后一道保险：模块自带的 hosts 只有 3 行模板（打包时写的）、hosts.full 也空，
    # 那就先同步重建一次再挂 —— 否则 KSU 挂上模板就是「规则 0 条」，
    # 用户看到的就是「每次更新模块规则都变 0，必须一键修复」。
    if ! _mt=$(rule_count "$MODDIR/system/etc/hosts") || ! _hf=$(rule_count "$DATA/hosts.full"); then
      echo 'rebuild: 规则副本不可确认，未自动挂载' >&2; _SKIP_MOUNT=1
    elif [ "$_mt" -lt 10 ] && [ "$_hf" -lt 10 ] && [ "${_REBUILD_FAILED:-0}" != 1 ] && [ "${_REBUILD_OK:-0}" != 1 ]; then
      if claim_auto_rebuild; then
        if ( ADB_NO_MOUNT=1 sh "$MODDIR/scripts/adblock.sh" rebuild ) >/dev/null 2>&1; then _REBUILD_OK=1; fi
      else _SKIP_MOUNT=1; fi
      _hf=$(rule_count "$DATA/hosts.full") || { _hf=; _SKIP_MOUNT=1; }
      _cnt1=$_hf
    fi
    [ "${_SKIP_MOUNT:-0}" = 1 ] || sh "$MODDIR/scripts/adblock.sh" mount >/dev/null 2>&1 || :
  fi
fi

# 把运行状态写回 module.prop，管理器模块页能直接看到「已生效 · 规则 N 条」
sh $MODDIR/scripts/adblock.sh status-desc >/dev/null 2>&1

# 未迁移的安装继续沿用历史联动；损坏的标记不触碰组件状态。
if [ -L "$DATA/skip_independent" ] || [ -e "$DATA/skip_independent" ]; then
  if [ -L "$DATA/skip_independent" ] || [ ! -f "$DATA/skip_independent" ] || [ -s "$DATA/skip_independent" ]; then
    echo '跳过组件模式状态未知：独立模式标记无效，未同步暂停状态' >&2
  fi
elif [ -f "$DATA/disabled" ] || [ -f "$DATA/suspended" ]; then
  sh "$MODDIR/scripts/skipapk.sh" setoff >/dev/null 2>&1
else
  sh "$MODDIR/scripts/skipapk.sh" unsetoff >/dev/null 2>&1
fi

# ---- 一次性开机动作（都跑完就退出，不常驻）----
# 实时域名观察：用户开过才启动
if [ -f $DATA/observe.enable ]; then
  ( sleep 20; sh $MODDIR/scripts/observe.sh bootstart >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
fi
# 只恢复新版明确登记的规则；旧开关不自动接管。
if [ -f "$DATA/firewall.managed.state" ]; then
  ( sleep 30; sh "$MODDIR/scripts/firewall_managed.sh" watch ) </dev/null >/dev/null 2>&1 &
fi
# 本地广告路径锁定：先按清单锁固定路径，再按通配模式扫常用 App 目录
if [ -f $DATA/pathlock.enable ]; then
  (
    sleep 90
    sh $MODDIR/scripts/pathlock.sh bootapply >/dev/null 2>&1
  ) </dev/null >/dev/null 2>&1 &
fi
# 系统广告开关 / XSOF 组件：用户开过才重跑（pm disable 持久，appops/设置会丢）；两组各按各的记录
if [ -s $DATA/system_applied.txt ]; then
  ( sleep 45; sh $MODDIR/scripts/system.sh reapply >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
fi
# 开屏广告缓存锁定：用户开过才在开机时补锁（和「路径锁定」一致）
# 以前这里只要模块没被禁用就无条件执行：装完什么都没点，开机一分钟后就清空并
# chattr +i 了 48 个 App 的缓存目录。用户升级/重装 App 时写不进去、卸载残留变多，
# 而且「卸载模块」不会自动解锁 —— 这属于未经用户同意的持久化改动，改成显式开启
if [ -f $DATA/splash.enable ] && [ ! -f $DATA/disabled ]; then
  ( sleep 60; sh $MODDIR/scripts/splash.sh bootapply >/dev/null 2>&1 ) </dev/null >/dev/null 2>&1 &
fi

# 无障碍 APK 的升级挪到开机后做（v3.9.108）：安装期 pm install 在管理器
# 安装模块的关键路径上，曾导致个别用户升级后软重启模块从 KSU 列表消失。
# 这里 boot_completed 已到位，后台静默升级，装不上也不影响模块本身。
# 只在「已装但版本旧」或「从没装过」时才跑，白天常用不会反复触发。
(
  _ai=$(pm list packages 2>/dev/null | grep -qx 'package:io.ksuadblock.skip' && echo 1 || echo 0)
  _aver=$(sed -n 's/^APKVER=//p' "$MODDIR/scripts/skipapk.sh" 2>/dev/null | head -n1)
  _old=$(cat "$DATA/skipapk.ver" 2>/dev/null)
  if [ "$_ai" = 0 ] || { [ -n "$_aver" ] && [ "$_old" != "$_aver" ]; }; then
    sleep 25
    if sh "$MODDIR/scripts/skipapk.sh" install >/dev/null 2>&1; then
      sh "$MODDIR/scripts/skipapk.sh" sync >/dev/null 2>&1
    fi
  fi
  # 仅隐藏本组件的桌面入口，不禁用无障碍服务；失败时保留错误以便核查。
  sh "$MODDIR/scripts/skipapk.sh" hide-launcher >> "$DATA/skipapk.hide.log" 2>&1 || :
) </dev/null >/dev/null 2>&1 &

# ---- 常驻守护：统一入口 ----
# 异步首次采样；守护随后每五分钟至多尝试一次，采样锁负责去重。
sh "$MODDIR/scripts/spawn.sh" /dev/null sh "$MODDIR/scripts/appstatus_snapshot.sh" refresh >/dev/null 2>&1 || :
# guard.sh 每 60 秒醒一次（纯 shell 内建判断），按需拉起：
#   · fgwatch（logcat 事件驱动，替代轮询；排除/跳过列表都为空时不启动）
#   · learn（应用监控列表非空时）
#   · stats（拦截统计）
#   · 每日自动更新（按 last_auto_ts 计时，不再用 sleep 86400 长循环）
#   · hosts 挂载看门狗（规则启用却没挂上时自动重挂）
sh $MODDIR/scripts/spawn.sh +$DATA/daemon.log sh $MODDIR/scripts/guard.sh daemon >/dev/null 2>&1
