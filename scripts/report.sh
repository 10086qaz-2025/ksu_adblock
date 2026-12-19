#!/system/bin/sh
# 一键反馈包：把排查需要的状态和日志打包成一个文本文件，用户可以直接复制/分享给作者。
# 设计原则：
#   · 收集排查用的状态，不附日志、自检原文或名单内容
#   · 规则来源仅保留顺序编号、开关及条数，不暴露网址、主机或用户自定义名称
#   · 输出纯文本（不压缩），手机上直接用「分享」发给作者最省事
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
# 用法：report.sh [输出路径|share] [share]
#   report.sh               → 写到 /sdcard/Download/ksu_adblock_report.txt
#   report.sh share         → 写同一位置并直接拉起系统分享面板
#   report.sh /tmp/x.txt    → 指定输出
SHARE=0
OUT=/sdcard/Download/ksu_adblock_report.txt
case "${1:-}" in
  '') ;;
  share) SHARE=1 ;;
  *) OUT=$1 ;;
esac
[ "${2:-}" = "share" ] && SHARE=1
case "$OUT" in /*) ;; *) OUT=/sdcard/Download/$OUT ;; esac

_sz() { [ -f "$1" ] && du -k "$1" 2>/dev/null | cut -f1 || echo 0; }
{
  echo "=================== 净网 · 去广告 反馈报告 ==================="
  echo "生成时间：$(date '+%F %T %Z')"
  echo
  echo "【设备】"
  for k in ro.product.brand ro.product.model ro.build.version.release ro.build.version.sdk \
           ro.miui.ui.version.name ro.product.cpu.abi; do
    _v=$(getprop $k 2>/dev/null); printf '  %s = %s\n' "$k" "${_v:-—}"
  done
  echo "  内核 = $(uname -r 2>/dev/null)"
  echo "  管理器 = ${KSU:+KernelSU}${MAGISK_VER:+Magisk $MAGISK_VER}${APATCH:+APatch}"
  echo
  echo "【模块】"
  grep -E '^(id|name|version|versionCode)=' "$MODDIR/module.prop" 2>/dev/null | sed 's/^/  /'
  echo "  build.rev = $(cat "$DATA/build.rev" 2>/dev/null || echo 无)"
  echo "  规则上限 = $(cat "$DATA/cap" 2>/dev/null || echo 默认200000)"
  echo
  echo "【规则状态】"
  echo "  应有规则 = $(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null || echo 0)"
  echo "  生效规则 = $(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null || echo 0)"
  echo "  挂载状态 = $(grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null && echo 已挂载 || echo 未挂载)"
  echo
  echo "【开关与状态】"
  for f in disabled paused suspended auto_update enabled \
           pathlock.enable splash.enable firewall.enable observe.enable; do
    [ -f "$DATA/$f" ] && echo "  $f = 存在"
  done
  echo "  暂停截止 = $(cat "$DATA/suspend.until" 2>/dev/null || echo 无)"
  echo
  echo "【规则来源】（序号|开关|条数；隐藏网址和名称）"
  _src_index=0
  sh "$MODDIR/scripts/adblock.sh" sources 2>/dev/null | while IFS='|' read -r _id _enabled _name _count _url; do
    case "$_id" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
    case "$_enabled" in 0|1) ;; *) continue ;; esac
    case "$_count" in ''|*[!0-9]*) continue ;; esac
    _src_index=$((_src_index+1))
    printf '  来源%s|%s|%s\n' "$_src_index" "$_enabled" "$_count"
  done
  echo
  echo "【已下载的规则文件】"
  _files=0; for _file in "$DATA/lists"/*.txt; do [ -f "$_file" ] && _files=$((_files+1)); done
  echo "  规则文件数 = $_files（文件名已隐藏）"
  echo
  echo "【白名单/黑名单】（域名已打码，只看条数是否合理）"
  _wl=$(grep -vcE '^[[:space:]]*(#|$)' "$DATA/whitelist.txt" 2>/dev/null | head -1); echo "  白名单 = ${_wl:-0} 条"
  echo "  手动放行 = $(grep -c . "$DATA/whitelist.manual.txt" 2>/dev/null || echo 0) 条"
  _bl=$(grep -vcE '^[[:space:]]*(#|$)' "$DATA/blacklist.txt" 2>/dev/null | head -1); echo "  黑名单 = ${_bl:-0} 条"
  _cs=$(grep -c '^custom_' "$DATA/sources.conf" 2>/dev/null | head -1); echo "  自定义源 = ${_cs:-0} 个"
  echo
  echo "【后台进程】"
  for n in guard fgwatch learn stats observe; do
    p=$(cat "$DATA/$n.pid" 2>/dev/null)
    if [ -n "$p" ] && [ -r "/proc/$p/cmdline" ] && grep -qa "/$n.sh" "/proc/$p/cmdline" 2>/dev/null; then
      echo "  $n = 运行中 (pid $p)"
    else
      echo "  $n = 未运行"
    fi
  done
  echo
  echo "【历史占用】（判断是否规则过多）"
  echo "  hosts.full = $(_sz "$DATA/hosts.full")KB"
  echo "  lists 合计 = $(du -sk "$DATA/lists" 2>/dev/null | cut -f1 || echo 0)KB"
  echo
  echo "【系统广告/组件状态】"
if [ -f "$MODDIR/scripts/system.sh" ]; then
  sh "$MODDIR/scripts/system.sh" status 2>/dev/null | sed 's/^/  /'
else
  echo "  （找不到 system.sh）"
fi
echo
echo "【最近一次更新的结果】"
if [ -f "$DATA/update.log" ]; then
  echo "  日志时间 = $(date -r "$DATA/update.log" '+%F %T' 2>/dev/null || echo 未知)"
  _fail=$(grep -c '✗' "$DATA/update.log" 2>/dev/null | head -1)
  echo "  失败源数 = ${_fail:-0}"
else
  echo "  没有更新日志（从未点过「下载最新规则」）"
fi
echo
echo "【能力探测】"
# 关键能力探测：很多「功能不生效」最后都归到这几条
echo "  nsenter  = $(command -v nsenter >/dev/null 2>&1 && echo 有 || echo 无)"
echo "  uiautomator = $(command -v uiautomator >/dev/null 2>&1 && echo 有 || echo 无)"
_probe_dir=$(umask 077; mktemp -d "$DATA/.report-probe.XXXXXXXX" 2>/dev/null)
_probe_result=不可用
if [ -n "$_probe_dir" ] && [ -d "$_probe_dir" ]; then
  if (umask 077; : > "$_probe_dir/probe") 2>/dev/null; then
    if chattr +i "$_probe_dir/probe" 2>/dev/null; then
      _probe_result=可用
      chattr -i "$_probe_dir/probe" 2>/dev/null || _probe_result=清理失败
    fi
    rm -f "$_probe_dir/probe" 2>/dev/null || _probe_result=清理失败
  fi
  rmdir "$_probe_dir" 2>/dev/null || _probe_result=清理失败
fi
echo "  chattr   = $_probe_result"
echo "  SELinux  = $(getenforce 2>/dev/null || echo 未知)"
echo "  Root     = $(id -u 2>/dev/null)"
echo "  系统 hosts inode = $(stat -c '%i %s' /system/etc/hosts 2>/dev/null)"
echo "  源文件 inode     = $(stat -c '%i %s' "$DATA/hosts.full" 2>/dev/null)"
echo "  规则上限 = $(cat "$DATA/cap" 2>/dev/null || echo 200000)"
echo "  白名单条数（真实）= $(grep -vcE '^[[:space:]]*(#|$)' "$DATA/whitelist.txt" 2>/dev/null | head -1)"
# 包存在性三路探测：pm path 对 disable-user 的包在部分 HyperOS 上会返回空，
# 单看它会误报「本机没有」（用户反馈的统计组件消失就是这个）
for _p in com.miui.analytics com.miui.guardprovider com.miui.securitycenter; do
  _a=$(pm path "$_p" >/dev/null 2>&1 && echo 1 || echo 0)
  _b=$(pm list packages -u -e "$_p" 2>/dev/null | grep -qx "package:$_p" && echo 1 || echo 0)
  _d=$(pm list packages -d "$_p" 2>/dev/null | grep -qx "package:$_p" && echo 1 || echo 0)
  echo "  包 $_p : pm-path=$_a list=$_b disabled-list=$_d"
done
echo
echo "日志和自检原文未包含：可能含自定义链接或其他敏感内容。"
  echo
  echo "=================== 报告结束 ==================="
} > "$OUT" 2>&1

echo "$OUT"
echo "size=$(_sz "$OUT")KB"

# share：生成完直接用系统分享面板发出去（用户不用去文件管理器翻目录）
# 用 am 发 SEND 意图、把报告正文放进 EXTRA_TEXT：
# 直接传 file:// 在 Android 7+ 会被拦（FileProvider 限制），传文本最稳，8KB 完全放得下。
if [ "$SHARE" = 1 ]; then
    if [ ! -s "$OUT" ]; then echo "share=fail 报告不存在"; exit 1; fi
    if command -v am >/dev/null 2>&1; then
      _txt=$(cat "$OUT" 2>/dev/null)
      am start --user 0 -a android.intent.action.SEND -t text/plain \
        --es android.intent.extra.SUBJECT "净网去广告 反馈报告 $(date '+%m-%d %H:%M')" \
        --es android.intent.extra.TEXT "$_txt" >/dev/null 2>&1 \
        && echo "share=ok" || echo "share=fail"
    else
      echo "share=no-am"
    fi
fi
