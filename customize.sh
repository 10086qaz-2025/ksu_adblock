SKIPUNZIP=0
# 安装日志：模块在 KSU 里"消失"多半是安装脚本某一步失败/超时，
# 把关键步骤记下来，下次能直接定位而不是靠猜。
_ILOG=/data/adb/ksu_adblock/install.log
mkdir -p /data/adb/ksu_adblock 2>/dev/null
: > "$_ILOG" 2>/dev/null
ilog() { echo "[$(date '+%F %T')] $*" >> "$_ILOG" 2>/dev/null; }
ilog "=== 开始安装 v3.9.98 ==="
ilog "MODPATH=$MODPATH KSU=$KSU APATCH=$APATCH MAGISK=$MAGISK_VER"
ui_print "========================================"
ui_print " 净网 · 去广告  v3.9.106"
ui_print " 一站式：域名拦截 + 开屏跳过 + 缓存锁定"
ui_print "        + 系统监控屏蔽 + 组件上传拦截"
ui_print ""
ui_print " by BaiLin + Xuan(惜故里丶) + coolapk10007"
ui_print "   + 阿灵 + 临渊羡鱼 + 明月清心 + dsh + AI 助手"
ui_print " 基于「去广告 v2.5」整合优化"
ui_print " 参考 XGuard v0.9.5 / 隐私护盾 v1.7 /"
ui_print " 去广告特别版 / XSOF Free 等模块"
ui_print "========================================"
if [ "$APATCH" = true ]; then ui_print "- 管理器：APatch / FolkPatch"
elif [ "$KSU" = true ]; then ui_print "- 管理器：KernelSU"
elif [ -n "$MAGISK_VER" ]; then ui_print "- 管理器：Magisk $MAGISK_VER"
else ui_print "- 管理器：未识别（按通用模块方式安装）"; fi
mkdir -p /data/adb/ksu_adblock/lists /data/adb/ksu_adblock/local
touch /data/adb/ksu_adblock/excluded_apps.txt
# 默认白名单：只补「从没有过」的情况，绝不覆盖用户已有内容。
# （v3.9.3~v3.9.4 的标记法有个反作用：升级时会把用户白名单整个换成默认，已修正。
#   10007 例外不写进这里，build 时作为独立层动态并入，用户界面里的白名单保持干净）
if [ -s /data/adb/ksu_adblock/whitelist.txt ]; then
  : > /data/adb/ksu_adblock/whitelist.init 2>/dev/null
  ui_print "- 保留现有白名单 $(grep -c . /data/adb/ksu_adblock/whitelist.txt) 条"
elif [ ! -f /data/adb/ksu_adblock/whitelist.init ] && [ -f "$MODPATH/rules/whitelist.default" ]; then
  cp -f "$MODPATH/rules/whitelist.default" /data/adb/ksu_adblock/whitelist.txt
  : > /data/adb/ksu_adblock/whitelist.init
  ui_print "- 已写入默认白名单 $(grep -c . /data/adb/ksu_adblock/whitelist.txt) 条（含 FCM 推送保护）"
fi
if [ ! -f /data/adb/ksu_adblock/force_block.txt ] && [ -f "$MODPATH/rules/force_block.default" ]; then
  { grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODPATH/rules/force_block.default" > /data/adb/ksu_adblock/force_block.txt; } || \
  { grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODPATH/rules/force_block.default" 2>/dev/null > /data/adb/ksu_adblock/force_block.txt; } || true
fi
if [ ! -s /data/adb/ksu_adblock/firewall.conf ] && [ -f "$MODPATH/rules/firewall.default.conf" ]; then
  cp -f "$MODPATH/rules/firewall.default.conf" /data/adb/ksu_adblock/firewall.conf
fi
# 权限设置全部加 || true：某一步失败也不能让安装判定失败（模块会"消失"）
set_perm_recursive $MODPATH 0 0 0755 0644 || ilog "set_perm_recursive MODPATH 失败"
set_perm_recursive $MODPATH/scripts 0 0 0755 0755 || ilog "set_perm_recursive scripts 失败"
set_perm $MODPATH/service.sh 0 0 0755 || true
set_perm $MODPATH/post-fs-data.sh 0 0 0755 || true
set_perm $MODPATH/uninstall.sh 0 0 0755 || true
set_perm $MODPATH/action.sh 0 0 0755 || true
ilog "权限设置完成"
for _abi in arm64-v8a armeabi-v7a; do
  [ -f "$MODPATH/bin/$_abi/xguard-monitor" ] && set_perm "$MODPATH/bin/$_abi/xguard-monitor" 0 0 0755
done
set_perm $MODPATH/system/etc/hosts 0 0 0644
DATA_DIR=/data/adb/ksu_adblock
# 判断是否首次安装：已有下载规则（lists 下有 txt）就说明是老用户升级，跳过 rebuild 省时间
_has_rules=0
for _f in "$DATA_DIR"/lists/*.txt "$DATA_DIR"/local/*.txt; do
  [ -s "$_f" ] && { _has_rules=1; break; }
done

if [ "$_has_rules" = "1" ]; then
  ui_print "- 检测到已有规则，保留现有配置（不用重新下载）"
  ui_print "  · 已下载源：$(ls "$DATA_DIR"/lists/*.txt 2>/dev/null | wc -l | tr -d ' ') 个"
  _cnt=$(grep -c '^0\.0\.0\.0' "$DATA_DIR/hosts.full" 2>/dev/null)
  _cnt=${_cnt:-0}
  [ "$_cnt" -gt 0 ] && ui_print "  · 现有规则约 ${_cnt} 条"
  # 老版本（含原版 v2.5）可能没有 hosts.full：只有模板会被一直挂着（0 条规则），
  # 用已下载的源离线重建一份（不联网，几秒），酷安用户实测踩过这个坑
  if [ "$_cnt" -lt 10 ]; then
    # 同上：不在安装期重建，排后台。首装时源很少（几乎没下载），后台几秒就完
    echo "missing" > "$DATA_DIR/rebuild.pending" 2>/dev/null
    ui_print "- 规则副本缺失，已排入后台任务（重启后自动生成）"
  fi
  # 规则的「生成逻辑」升级了（脚本里记着 BUILDREV）：旧版生成的规则副本不会自己变
  # （v3.9.83：强制拦截域名会被旧的白名单逻辑放行），不重建的话要等下次更新规则才换。
  # 和上一步一样只用已下载的源离线重建，不联网；规则多的话要几十秒
  _brev=$(grep -m1 '^BUILDREV=' "$MODPATH/scripts/adblock.sh" 2>/dev/null | cut -d= -f2)
  if [ "$_cnt" -ge 10 ] && [ -n "$_brev" ] && [ "$(cat "$DATA_DIR/build.rev" 2>/dev/null)" != "$_brev" ]; then
    # 规则生成逻辑变了（BUILDREV 提升）。这里**不在安装期重建**：
    # 17 万条要跑 20 个 sort/awk 全量遍历，手机上 20~60 秒，安装界面看着像卡死，
    # 用户还以为刷写失败（多次反馈「刷模块很慢」）。
    # 改为写一个待重建标记，开机时由 service.sh 在后台跑，安装几秒就结束。
    echo "$_brev" > "$DATA_DIR/rebuild.pending" 2>/dev/null
    ui_print "- 规则生成逻辑有更新，已排入后台任务（重启后自动完成，安装不再卡住）"
  else
    ui_print "- 规则生成逻辑未变，无需重建"
  fi
  # 老版 hosts.full 首行没有本模块标记：补上，自检才不会误报「被其他模块接管」
  if [ "$_cnt" -ge 10 ] && [ "$(head -n1 "$DATA_DIR/hosts.full" 2>/dev/null)" != "# ksu_adblock" ]; then
    printf '# ksu_adblock\n' > "$DATA_DIR/hosts.full.mk"
    cat "$DATA_DIR/hosts.full" >> "$DATA_DIR/hosts.full.mk"
    cat "$DATA_DIR/hosts.full.mk" > "$DATA_DIR/hosts.full" && rm -f "$DATA_DIR/hosts.full.mk"
  fi
  # 把完整规则副本带进模块：重启后 KSU 挂的 就是完整规则
  if [ "$_cnt" -ge 10 ] && [ -s "$DATA_DIR/hosts.full" ]; then
    cp -f "$DATA_DIR/hosts.full" "$MODPATH/system/etc/hosts"
    chmod 644 "$MODPATH/system/etc/hosts" 2>/dev/null
    if [ -f "$DATA_DIR/rebuild.pending" ]; then
      ui_print "- 已带入现有规则 ${_cnt} 条（重启后会用新逻辑重生成）"
    else
      ui_print "- 已带入现有规则 ${_cnt} 条，重启后直接生效"
    fi
  fi
  ui_print "- 升级后如规则未变，无需重新下载"
else
  ui_print "- 首次安装：生成内置基础规则（离线可用，约 190 条，只需几秒）…"
  # 首装规则少（只有内置 259 条），同步跑完很快，不必延到后台。
  # 真正慢的是「老用户 17 万条 + BUILDREV 变更」那种，已改为开机后台（见上面分支）。
  ADB_NO_MOUNT=1 sh "$MODPATH/scripts/adblock.sh" rebuild >/dev/null 2>&1 || ilog "rebuild(首装) 失败或超时"
  ui_print "  · 完成"
  ui_print "- 说明：内置只有基础规则，不含广告大表。"
  ui_print "  请打开 WebUI 点「下载最新规则」联网下载完整规则"
  ui_print "  （约 20 个源，视网络 1~3 分钟，界面会显示进度，请勿退出）"
fi
if [ "$KSU" = true ] && [ "$APATCH" != true ]; then
  ui_print "- 提示：KernelSU 未启用「元模块」时不自动挂载模块文件；"
  ui_print "  本模块开机后会自动把 hosts 挂载生效，无需安装元模块"
fi
ui_print "========================================"
ui_print " 安装完成"
ui_print ""
ui_print " 下一步（重启后）："
ui_print "  1. 重启手机（或点模块页的「打开」进 WebUI）"
ui_print "  2. WebUI 首页点「下载最新规则」拉完整规则"
ui_print "     等日志出现 DONE（约 1~3 分钟，别退出）"
ui_print "  3. 点「一键自检」确认 9 项全绿"
ui_print ""
ui_print " 常用功能："
ui_print "  · 临时暂停：银行/游戏检测挂载时用，到点自动恢复"
ui_print "  · 应用监控：翻安装包找广告域名，可批量拦截"
  ui_print "  · 开屏跳过/缓存锁定：拦不住的开屏广告用这两层兜底"
ui_print "  · 无障碍跳过（可选）：想覆盖更久，去「应用」页手动开启，会先问一次"
ui_print "  · 遇到问题：首页「生成并分享」把报告发给作者"
ui_print ""
ui_print " 注意：规则总量建议 15 万条内，太多会拖慢解析"
ui_print "========================================"
# 无障碍跳过 APK：只「装上」，不自动开无障碍。
# 无障碍是 Android 最重的权限（能读屏幕所有文字、能替你点击），必须用户自己在 WebUI 里确认开启，
# 脚本偷偷打开是越权。APK 只有 17KB，失败也不影响模块本身。
if [ -f "$MODPATH/bin/skip/ksu-skip.apk" ]; then
  _ai=$(pm list packages 2>/dev/null | grep -qx 'package:io.ksuadblock.skip' && echo 1 || echo 0)
  # 判断已装 APK 是不是新版：用 skipapk.sh 的 APKVER 比对 DATA 里的 skipapk.ver。
  # 以前这里只看「装没装」，老用户从旧模块升级后会跳过安装 —— APK 还是旧版（含误触 bug/对齐问题）。
  _aver=$(sed -n 's/^APKVER=//p' "$MODPATH/scripts/skipapk.sh" 2>/dev/null | head -n1)
  _old=$(cat "$DATA_DIR/skipapk.ver" 2>/dev/null)
  if [ "$_ai" = 0 ] || { [ -n "$_aver" ] && [ "$_old" != "$_aver" ]; }; then
    _ar=$(pm install -r -d "$MODPATH/bin/skip/ksu-skip.apk" 2>&1)
    case "$_ar" in
      *Success*) ilog "无障碍跳过 APK 已安装（未开启无障碍，需在 WebUI 里自己确认）" ;;
      *INCOMPATIBLE*|*signatures*|*Signature*)
        pm uninstall io.ksuadblock.skip >/dev/null 2>&1
        _ar2=$(pm install -r -d "$MODPATH/bin/skip/ksu-skip.apk" 2>&1)
        case "$_ar2" in
          *Success*) ilog "无障碍跳过 APK 已重装（签名变化，无障碍需重新开启）" ;;
          *) ilog "无障碍跳过 APK 安装失败：$_ar2" ;;
        esac ;;
      *) ilog "无障碍跳过 APK 安装失败：$_ar" ;;
    esac
  else
    ilog "无障碍跳过 APK 已是最新，跳过"
  fi
fi

ilog "=== 安装结束（成功）==="
# 显式成功退出：脚本中间任何一条命令返回非 0 都不该让管理器判定安装失败
exit 0
