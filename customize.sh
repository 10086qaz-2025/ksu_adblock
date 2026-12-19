SKIPUNZIP=0
# 安装日志：模块在 KSU 里"消失"多半是安装脚本某一步失败/超时，
# 把关键步骤记下来，下次能直接定位而不是靠猜。
DATA_DIR=${ADB_DATA:-/data/adb/ksu_adblock}
_ILOG=$DATA_DIR/install.log
mkdir -p "$DATA_DIR" 2>/dev/null
: > "$_ILOG" 2>/dev/null
ilog() { echo "[$(date '+%F %T')] $*" >> "$_ILOG" 2>/dev/null; }
ilog "=== 开始安装 v3.9.131 测试版 ==="
ilog "MODPATH=$MODPATH KSU=$KSU APATCH=$APATCH MAGISK=$MAGISK_VER"
ui_print "========================================"
ui_print " 净网 · 去广告  v3.9.131 测试版"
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
mkdir -p "$DATA_DIR/lists" "$DATA_DIR/local"
touch "$DATA_DIR/excluded_apps.txt"
# 只在配置不存在时初始化；缓存规则是否存在不能代表用户有没有配置。
if [ ! -e "$DATA_DIR/sources.conf" ] && [ -f "$MODPATH/rules/sources.default" ]; then
  _conf_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  case "$_conf_boot" in ''|*[!A-Fa-f0-9-]*) _conf_boot=unknown ;; esac
  _conf_lock=$DATA_DIR/sources.lock.$_conf_boot
  _attempt=0
  while ! mkdir "$_conf_lock" 2>/dev/null; do
    _attempt=$((_attempt + 1))
    [ "$_attempt" -ge 30 ] && break
    sleep 1
  done
  if [ "$_attempt" -lt 30 ]; then
    if [ ! -e "$DATA_DIR/sources.conf" ]; then
      cp "$MODPATH/rules/sources.default" "$DATA_DIR/sources.install.$$" 2>/dev/null && \
        chmod 600 "$DATA_DIR/sources.install.$$" && mv -f "$DATA_DIR/sources.install.$$" "$DATA_DIR/sources.conf"
      rm -f "$DATA_DIR/sources.install.$$"
    fi
    rmdir "$_conf_lock" 2>/dev/null
  else
    ilog "规则源配置锁被占用，跳过初始化"
  fi
fi
# 默认白名单：只补「从没有过」的情况，绝不覆盖用户已有内容。
# （v3.9.3~v3.9.4 的标记法有个反作用：升级时会把用户白名单整个换成默认，已修正。
#   10007 例外不写进这里，build 时作为独立层动态并入，用户界面里的白名单保持干净）
_wl_init_ok=1
if ADB_DATA="$DATA_DIR" sh "$MODPATH/scripts/adblock.sh" whitelist_init; then
  ui_print "- 白名单初始化已检查"
else
  _wl_init_ok=0
  ui_print "! 白名单状态未知或有未完成事务，已保留现场；规则生成可能不可用，请人工核查"
  ilog "白名单初始化失败或事务未完成；未确认一致性"
fi
if [ ! -f "$DATA_DIR/force_block.txt" ] && [ -f "$MODPATH/rules/force_block.default" ]; then
  { grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODPATH/rules/force_block.default" > "$DATA_DIR/force_block.txt"; } || \
  { grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODPATH/rules/force_block.default" 2>/dev/null > "$DATA_DIR/force_block.txt"; } || true
fi
# 已存在的空文件也是用户配置；符号链接（含失效链接）同样不能覆盖。
if [ ! -e "$DATA_DIR/firewall.conf" ] && [ ! -L "$DATA_DIR/firewall.conf" ] && [ -f "$MODPATH/rules/firewall.default.conf" ]; then
  # 在同一目录准备完整内容，再以不覆盖已有路径的硬链接发布。
  # 其他操作在检查后创建配置时，ln 会失败，不会覆盖对方的数据。
  _fw_tmp=$(mktemp "$DATA_DIR/.firewall.conf.XXXXXXXX" 2>/dev/null)
  if [ -n "$_fw_tmp" ]; then
    if cp "$MODPATH/rules/firewall.default.conf" "$_fw_tmp" && chmod 600 "$_fw_tmp"; then
      # -T 禁止把目标目录当作链接目录；不支持该选项时宁可不初始化。
      if ! ln -T "$_fw_tmp" "$DATA_DIR/firewall.conf" 2>/dev/null; then
        if [ -e "$DATA_DIR/firewall.conf" ] || [ -L "$DATA_DIR/firewall.conf" ]; then
          ilog '防火墙配置已存在，保留现状'
        else
          ilog '防火墙默认配置无法安全创建'
          ui_print '! 防火墙默认配置未创建；已有规则不会被清理，请检查后再使用相关功能'
        fi
      fi
    else
      ilog '防火墙默认配置准备失败，未覆盖配置'
      ui_print '! 防火墙默认配置准备失败；请检查后再使用相关功能'
    fi
    rm -f "$_fw_tmp"
  else
    ilog '防火墙默认配置临时文件创建失败，未覆盖配置'
    ui_print '! 防火墙默认配置临时文件创建失败；请检查后再使用相关功能'
  fi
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
    ui_print "- 规则生成逻辑有更新，已排入后台任务（重启后尝试生成）"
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
      ui_print "- 已带入现有规则 ${_cnt} 条（重启后尝试用新逻辑重生成）"
    else
      ui_print "- 已带入现有规则 ${_cnt} 条；重启后请核查挂载状态"
    fi
  fi
  ui_print "- 升级后如规则未变，无需重新下载"
else
  ui_print "- 首次安装：生成内置基础规则（离线可用，约 190 条，只需几秒）…"
  # 首装规则少（只有内置 259 条），同步跑完很快，不必延到后台。
  # 真正慢的是「老用户 17 万条 + BUILDREV 变更」那种，已改为开机后台（见上面分支）。
  if ADB_NO_MOUNT=1 sh "$MODPATH/scripts/adblock.sh" rebuild >/dev/null 2>&1; then
    ui_print "  · 规则文件已生成，实际挂载仍需确认"
  else
    _wl_init_ok=0
    ilog "rebuild(首装) 失败或超时"
    ui_print "  ! 规则生成未完成，请检查日志；不能视为已生效"
  fi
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
if [ "$_wl_init_ok" != 1 ]; then
  ui_print " ! 安装文件已复制，但白名单或规则生成未确认；请先核查再使用"
fi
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
# 无障碍跳过 APK：不在安装阶段 pm install。
# v3.9.106 起这里会比对 APKVER 自动重装 APK —— 但安装脚本跑在管理器安装模块的
# 关键路径上：pm install 慢、可能被 ROM 拦截/弹窗，个别用户升级后软重启
# 模块就在 KSU 里消失了（101 没这段就没事）。安装脚本现在只记录，不动包管理器；
# 新 APK 由 service.sh 开机后（boot_completed 已到位）在后台安装，失败也不影响模块。
if [ -f "$MODPATH/bin/skip/ksu-skip.apk" ]; then
  _aver=$(sed -n 's/^APKVER=//p' "$MODPATH/scripts/skipapk.sh" 2>/dev/null | head -n1)
  _old=$(cat "$DATA_DIR/skipapk.ver" 2>/dev/null)
  ilog "无障碍跳过 APK：包内版本 ${_aver:-?}，已记录 ${_old:-无}（开机后自动升级，不在安装期装）"
fi

# 备份一份完好的 module.prop：运行期 description 会被重写，写坏时 post-fs-data.sh 用它自愈
cp -f "$MODPATH/module.prop" "$MODPATH/module.prop.bak" 2>/dev/null || true

if [ "$_wl_init_ok" = 1 ]; then ilog "=== 安装结束（文件已安装；生效待确认）==="
else ilog "=== 安装结束（白名单或规则生成未确认）==="; fi
# 显式成功退出：脚本中间任何一条命令返回非 0 都不该让管理器判定安装失败
exit 0
