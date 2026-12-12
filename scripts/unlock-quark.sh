#!/system/bin/sh
# 夸克网盘 / 浏览器下载失效的恢复脚本（本地广告路径锁定误伤）
#
# 什么时候用：刷过本模块、开过「本地广告路径锁定 / 全部锁」后，
#   夸克网盘下载不了、存图异常、文件写不进去。
#
# 怎么用（任选其一，都要 root）：
#   A. 模块 WebUI → 应用页 → 本地广告路径锁定 → 点「全部解锁」
#   B. root 终端执行：
#        sh /data/adb/modules/ksu_adblock/scripts/unlock-quark.sh
#      （模块被禁用/卸载导致脚本不在了，就把本文件拷到 /sdcard/ 再 sh 它）
#   C. 直接卸载模块 + 重启（uninstall.sh 会解锁，但别只「禁用」，禁用不解锁）
#
# 原理：夸克被锁的是 chattr +i / chmod 000，锁在文件系统上，与模块开关无关。
#   本脚本只处理 com.quark.browser 相关路径，不动其他 App。

targets() {
  # 从模块自带清单里取全部夸克路径（三种前缀 + 媒体区）
  for f in /data/adb/modules/ksu_adblock/rules/pathlock.txt \
           /data/adb/ksu_adblock/pathlock_done.txt \
           /data/adb/ksu_adblock/pathlock_user.txt; do
    [ -f "$f" ] && grep 'com\.quark\.browser' "$f" 2>/dev/null
  done
  # 再直接扫一遍夸克的实际数据目录，把里面被设成不可变/000 的目录也解掉
  for base in /data/data/com.quark.browser \
              /data/user/0/com.quark.browser \
              /data/user_de/0/com.quark.browser \
              /data/media/0/Android/data/com.quark.browser; do
    [ -d "$base" ] || continue
    find "$base" -maxdepth 6 \( -type d -o -type f \) -print 2>/dev/null
  done
}

n=0
targets | sort -u | while IFS= read -r p; do
  [ -e "$p" ] || continue
  case "$p" in /data/*) ;; *) continue ;; esac
  m=$(stat -c %a "$p" 2>/dev/null)
  imm=0
  la=$(lsattr -d "$p" 2>/dev/null || toybox lsattr -d "$p" 2>/dev/null)
  case "${la%% *}" in *i*) imm=1 ;; esac
  # 只处理被本模块锁过的状态：带 immutable，或权限 000/400
  # 注意 chmod 000 后 stat 可能返回 "0"，必须一起认，否则弱锁解不开
  case "$m" in 0|00|000|400|0400) weak=1 ;; *) weak=0 ;; esac
  if [ "$imm" = 0 ] && [ "$weak" = 0 ]; then continue; fi
  chattr -i "$p" 2>/dev/null || toybox chattr -i "$p" 2>/dev/null
  if [ -d "$p" ]; then
    [ "$weak" = 1 ] && chmod 755 "$p" 2>/dev/null
  else
    [ "$weak" = 1 ] && chmod 644 "$p" 2>/dev/null
  fi
  n=$((n+1))
done

echo "已处理夸克相关的锁定路径。"
echo "如果仍下载不了："
echo "  1) 重启一次手机（清掉夸克进程持有的旧句柄）"
echo "  2) 系统设置 → 应用 → 夸克 → 清除缓存（不要清数据，会丢登录）"
echo "  3) 确认模块 WebUI 里「本地广告路径锁定」是未开启状态"
echo "  4) 装 v3.0.1+ 并把 com.quark.browser 留在「排除的 App」里"
