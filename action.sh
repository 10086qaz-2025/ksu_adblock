#!/system/bin/sh
# 管理器里的「操作」按钮（Magisk / KernelSU 等支持 action 的管理器）：一键更新规则。
# 以前这里写死 ${0%/*}，而管理器执行 action.sh 时 $0 常常是相对路径或空字符串，
# 结果 MODDIR 变成 "." 或空，下面的路径全部指错，点了「操作」直接报找不到文件。
# 这里用脚本自身位置定位，定位失败再退回模块的固定安装路径。
MODDIR=${0%/*}
case "$MODDIR" in
  /*/ksu_adblock|/*/ksu_adblock/) ;;
  *) MODDIR=/data/adb/modules/ksu_adblock ;;
esac
[ -f "$MODDIR/scripts/adblock.sh" ] || MODDIR=/data/adb/modules/ksu_adblock
if [ ! -f "$MODDIR/scripts/adblock.sh" ]; then
  echo "找不到模块目录（/data/adb/modules/ksu_adblock），请确认模块已安装并重启过"
  exit 1
fi
echo "净网 · 去广告：开始更新规则（会下载全部已开启的源，约 1~3 分钟）"
sh "$MODDIR/scripts/adblock.sh" update
rc=$?
echo "----------------------------------------"
if [ "$rc" -ne 0 ]; then
  echo "更新未完成；规则源可能已部分更新，实际生效状态请在 WebUI 自检。"
else
  echo "更新命令已完成；系统实际拦截效果请在 WebUI 自检。"
fi
echo "本进程可见：$(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null) 条"
exit "$rc"
