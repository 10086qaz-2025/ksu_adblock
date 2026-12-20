#!/system/bin/sh
# 开机脚本
# 架构（移植自 v2.5）：常驻守护统一交给 guard.sh 管理——按需启动、挂掉自动拉起、
# 顺带执行每日自动更新；本脚本只做一次性的开机动作，不再自己起一堆 while 循环。
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 5; done
echo 0 > $DATA/boot_count
# 沿用旧版 PID 清理行为；软重启可能仍有旧 worker 在运行，不能据此确认去重。
# 完整修复需要统一进程身份和启动预约，不能仅靠 PID 文件判断。
for _n in guard fgwatch learn stats skip appwatch observe; do rm -f $DATA/$_n.pid; done
# 沿用旧版预约清理以避免永久阻断自愈；旧 worker 状态仍可能未知。
# 新式 boot ID 预约不在服务重启时清除。
rm -f $DATA/.autoheal.tried 2>/dev/null

# 上次开机若停在「应用排除暂停」状态（paused 且没有 suspended），恢复完整规则。
# 用户主动的定时暂停必须跨重启保持到期：此时不能 resume，也不能在下面重新 mount。
if [ -f "$DATA/paused" ] && [ ! -f "$DATA/suspended" ]; then
  sh "$MODDIR/scripts/adblock.sh" resume >/dev/null 2>&1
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
if [ -f "$DATA/rebuild.pending" ]; then
  _cnt0=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _cnt0=${_cnt0:-0}
  if [ "$_cnt0" -lt 10 ]; then
    # 副本是空的：这一步同步做，因为挂载要等它。已下载过源的话十几秒内完成。
    if ( ADB_NO_MOUNT=1 sh "$MODDIR/scripts/adblock.sh" rebuild ) >/dev/null 2>&1; then
      _REBUILD_OK=1
    else
      # 本次已失败，不在下面的空副本兜底中立即重复同步重建。
      _REBUILD_FAILED=1
    fi
    _cnt1=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _cnt1=${_cnt1:-0}
  else
    # 重建完成后才尝试挂载，避免先挂旧 inode 导致新规则无法安全替换。
    sh "$MODDIR/scripts/spawn.sh" "$DATA/rebuild.log" sh -c '
      D=${ADB_DATA:-/data/adb/ksu_adblock}
      if ! ADB_NO_MOUNT=1 sh "$1/scripts/adblock.sh" rebuild >/dev/null 2>&1; then
        echo "rebuild: failed, pending retained"
        exit 1
      fi
      n=$(grep -c "^0\.0\.0\.0" "$D/hosts.full" 2>/dev/null); n=${n:-0}
      echo "rebuild: $n rules"
      if [ "$n" -ge 10 ]; then
        if [ ! -f "$D/suspended" ] && [ ! -f "$D/disabled" ] && [ ! -f "$D/paused" ]; then
          if sh "$1/scripts/adblock.sh" mount >/dev/null 2>&1; then
            rm -f "$D/rebuild.pending"
            echo "rebuild: mounted"
          else
            echo "rebuild: mount failed, pending retained"
          fi
        else
          echo "rebuild: mount skipped (disabled or paused), pending retained"
        fi
        sh "$1/scripts/adblock.sh" status-desc >/dev/null 2>&1
      fi
    ' _ "$MODDIR" >/dev/null 2>&1
    # 旧副本已经挂上了，下面不再重复挂
    _SKIP_MOUNT=1
  fi
fi
if [ "${_SKIP_MOUNT:-0}" != 1 ]; then
  if [ ! -f "$DATA/disabled" ] && [ ! -f "$DATA/suspended" ]; then
    # 最后一道保险：模块自带的 hosts 只有 3 行模板（打包时写的）、hosts.full 也空，
    # 那就先同步重建一次再挂 —— 否则 KSU 挂上模板就是「规则 0 条」，
    # 用户看到的就是「每次更新模块规则都变 0，必须一键修复」。
    _mt=$(grep -c '^0\.0\.0\.0' "$MODDIR/system/etc/hosts" 2>/dev/null); _mt=${_mt:-0}
    _hf=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _hf=${_hf:-0}
    if [ "$_mt" -lt 10 ] && [ "$_hf" -lt 10 ] && [ "${_REBUILD_FAILED:-0}" != 1 ]; then
      if ( ADB_NO_MOUNT=1 sh "$MODDIR/scripts/adblock.sh" rebuild ) >/dev/null 2>&1; then _REBUILD_OK=1; fi
      _hf=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _hf=${_hf:-0}
      _cnt1=$_hf
    fi
    if sh "$MODDIR/scripts/adblock.sh" mount >/dev/null 2>&1; then
      if [ "${_REBUILD_OK:-0}" = 1 ] && [ "${_cnt1:-0}" -ge 10 ]; then rm -f "$DATA/rebuild.pending"; fi
    fi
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
# 组件上传拦截（移植自隐私护盾）：用户开过才启动
if [ -f $DATA/firewall.enable ]; then
  ( sleep 30; sh $MODDIR/scripts/firewall.sh guard ) </dev/null >/dev/null 2>&1 &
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
# guard.sh 每 60 秒醒一次（纯 shell 内建判断），按需拉起：
#   · fgwatch（logcat 事件驱动，替代轮询；排除/跳过列表都为空时不启动）
#   · learn（应用监控列表非空时）
#   · stats（拦截统计）
#   · 每日自动更新（按 last_auto_ts 计时，不再用 sleep 86400 长循环）
#   · hosts 挂载看门狗（规则启用却没挂上时自动重挂）
sh $MODDIR/scripts/spawn.sh +$DATA/daemon.log sh $MODDIR/scripts/guard.sh daemon >/dev/null 2>&1
