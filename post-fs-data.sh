#!/system/bin/sh
# Boot-safety: if 3 cold boots in a row never finish, disable this module.
# ⚠ 软重启（热重启）和冷启动共用内核：/proc/sys/kernel/random/boot_id 不会变。
#   以前每次 soft-reboot 都会把 boot_count +1，而 service.sh 要等
#   sys.boot_completed=1 才把它清 0；软重启连着来两次、boot_completed 没等到，
#   计数就凑满 3 → touch disable → 模块在 KernelSU 里变成停用/看不到
#   （酷安反馈：106 升级后软重启两次模块就没了；101 没有这段时没事）。
#   现在只对「换了 boot_id 的真正开机」计数，软重启完全不计。
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock
mkdir -p $DATA

# module.prop 自愈：description 是运行期重写的（状态行），
# 万一被写坏/写空，KernelSU 读不到 id 就会把模块从列表里丢掉。
# 正常情况不会触发；有 .bak 且内容完整就恢复。
_p=$MODDIR/module.prop
if [ ! -s "$_p" ] || ! grep -q '^id=' "$_p" 2>/dev/null; then
  if [ -s "$_p.bak" ] && grep -q '^id=' "$_p.bak" 2>/dev/null; then
    cp -f "$_p.bak" "$_p" 2>/dev/null
    chmod 644 "$_p" 2>/dev/null
    echo "$(date '+%F %T') module.prop 空了，已从 .bak 恢复" >> "$DATA/safety.log"
  fi
fi

BID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
LAST=$(cat "$DATA/boot_id" 2>/dev/null)
if [ -n "$BID" ]; then
  echo "$BID" > "$DATA/boot_id" 2>/dev/null
  # 同一个 boot_id = 同一次内核启动（soft-reboot）→ 不算「开机失败」
  [ "$BID" = "$LAST" ] && exit 0
fi

n=$(cat $DATA/boot_count 2>/dev/null); n=$((${n:-0}+1))
echo $n > $DATA/boot_count
if [ $n -ge 3 ]; then
  touch $MODDIR/disable
  # 注意：只写临时文件再改名，避免把 hosts 截断成 0 字节
  printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' > "$MODDIR/system/etc/hosts.tmp" 2>/dev/null && mv -f "$MODDIR/system/etc/hosts.tmp" "$MODDIR/system/etc/hosts" 2>/dev/null
  echo 0 > $DATA/boot_count
  echo "$(date '+%F %T') auto-disabled: boot did not complete $n times in a row" >> $DATA/safety.log
fi
