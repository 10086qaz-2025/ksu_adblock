#!/system/bin/sh
# 卸载清理：先把所有「锁」撤掉，再删数据目录
# 原则：宁可多解锁一次，也不要留下 chattr +i 的残留文件（App 会一直写不进去）
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock

# 让守护循环自然退出（它靠 enable 标记判断）
rm -f "$DATA/firewall.enable" "$DATA/pathlock.enable" "$DATA/observe.enable" 2>/dev/null

# 组件上传拦截：删规则、恢复 appops
[ -f "$MODDIR/scripts/firewall.sh" ] && sh "$MODDIR/scripts/firewall.sh" clear >/dev/null 2>&1

# ---- 路径锁定 / 开屏锁定：逐条解锁 ----
# 只靠「记录文件 + 当前规则」不够：
#   · 升级后规则清单变了，旧版锁过、新版没有的路径会从当前清单消失
#   · 记录文件可能因为清理/异常而缺失
# 所以这里把三个来源都扫一遍，任何一个能覆盖到就解开。
unlock_paths() {
  _f=$1
  [ -f "$_f" ] || return 0
  while IFS= read -r _p; do
    case "$_p" in
      /data/*) ;;
      *) continue ;;
    esac
    [ -e "$_p" ] || continue
    # 判断是否「本模块锁过」：权限 000/400，或带 immutable 标志。
    # 两者都不是就跳过，避免把 App 自己设的 immutable 或正常权限解开。
    _m=$(stat -c %a "$_p" 2>/dev/null)
    _imm=0
    _la=$(lsattr -d "$_p" 2>/dev/null || toybox lsattr -d "$_p" 2>/dev/null)
    case "${_la%% *}" in *i*) _imm=1 ;; esac
    # chmod 000 后 stat 可能返回 "0" 而非 "000"，都要认，否则弱锁解不开
    case "$_m" in 0|00|000|400|0400) _weak=1 ;; *) _weak=0 ;; esac
    if [ "$_imm" = 0 ] && [ "$_weak" = 0 ]; then
      continue
    fi
    chattr -i "$_p" 2>/dev/null
    if [ -d "$_p" ]; then
      [ "$_weak" = 1 ] && chmod 755 "$_p" 2>/dev/null
    elif [ "$_m" = "400" ] && [ ! -s "$_p" ]; then
      # 弱锁占位文件（空 + 0400）：删掉，让 App 能重建目录
      rm -f "$_p" 2>/dev/null
    else
      [ "$_weak" = 1 ] && chmod 644 "$_p" 2>/dev/null
    fi
  done < "$_f"
}

# 1) 记录文件（真正锁过哪些）
unlock_paths "$DATA/pathlock_done.txt"
# 2) 用户自己加的路径 + 当前规则清单
[ -f "$DATA/pathlock_user.txt" ] && unlock_paths "$DATA/pathlock_user.txt"
[ -f "$MODDIR/rules/pathlock.txt" ] && unlock_paths "$MODDIR/rules/pathlock.txt"
# 3) 用脚本自带的完整解锁（覆盖规则表 + 通配命中的组合，保持原行为）
[ -f "$MODDIR/scripts/pathlock.sh" ] && sh "$MODDIR/scripts/pathlock.sh" unlock >/dev/null 2>&1

# 开屏锁定：记录 + 规则表
if [ -f "$MODDIR/scripts/splash.sh" ]; then
  sh "$MODDIR/scripts/splash.sh" unlockall >/dev/null 2>&1
fi
# 开屏锁定记录是「包名 路径」，转成绝对路径再补一遍
if [ -f "$DATA/splash_locked.list" ]; then
  while read -r _pkg _rel; do
    [ -n "$_pkg" ] && [ -n "$_rel" ] || continue
    case "$_rel" in
      @sdcard:*) _t="/data/media/0/Android/data/$_pkg/${_rel#@sdcard:}" ;;
      *)         _t="/data/data/$_pkg/$_rel" ;;
    esac
    [ -e "$_t" ] || continue
    chattr -i "$_t" 2>/dev/null
    if [ -f "$_t" ] && [ ! -s "$_t" ] && [ "$(stat -c %a "$_t" 2>/dev/null)" = "400" ]; then
      rm -f "$_t" 2>/dev/null
    fi
  done < "$DATA/splash_locked.list"
fi

# 停止观察进程
[ -f "$MODDIR/scripts/observe.sh" ] && sh "$MODDIR/scripts/observe.sh" stop >/dev/null 2>&1

# 无障碍跳过 APK：模块卸载要把它一起撤掉，否则会残留。
# 顺序很重要：先关无障碍（否则设置里会留一条指向已删应用的死服务），再 uninstall。
# 用 skipapk.sh remove 而不是直接 pm uninstall：它内部会先 disable 再卸载。
if [ -f "$MODDIR/scripts/skipapk.sh" ]; then
  sh "$MODDIR/scripts/skipapk.sh" remove >/dev/null 2>&1
else
  pm uninstall io.ksuadblock.skip >/dev/null 2>&1
fi

rm -rf /data/adb/ksu_adblock
