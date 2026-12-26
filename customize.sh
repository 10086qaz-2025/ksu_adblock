SKIPUNZIP=0
# 安装日志：模块在 KSU 里"消失"多半是安装脚本某一步失败/超时，
# 把关键步骤记下来，下次能直接定位而不是靠猜。
DATA_DIR=${ADB_DATA:-/data/adb/ksu_adblock}
_pl_install_kind=existing
if [ ! -L "$DATA_DIR" ] && [ ! -e "$DATA_DIR" ]; then _pl_install_kind=fresh; fi
if [ -L "$DATA_DIR" ] || { [ -e "$DATA_DIR" ] && [ ! -d "$DATA_DIR" ]; }; then
  ui_print '! 数据目录不可信，已停止安装，未修改该目录'
  exit 1
fi
mkdir -p "$DATA_DIR" 2>/dev/null || { ui_print '! 无法访问数据目录'; exit 1; }
_dmeta=$(stat -c '%u:%a' "$DATA_DIR" 2>/dev/null) || _dmeta=
case "$_dmeta" in
  0:[0-7][0145][0145]) : ;;
  *)
    # 不少管理器/旧版本会用 umask 002 或 000 创建数据目录（0775/0777）。
    # 旧版（142 前）没有这项校验也一直能安装；这里先收回其他用户写权限，
    # 无法修正时只警告并继续，不能再让整个安装以 exit 1 失败。
    _duid=${_dmeta%%:*}; _dmode=${_dmeta#*:}
    if [ "$_duid" = 0 ] && [ -n "$_dmode" ]; then
      chmod go-w "$DATA_DIR" 2>/dev/null
      _dmeta=$(stat -c '%u:%a' "$DATA_DIR" 2>/dev/null) || _dmeta=
    fi
    case "$_dmeta" in
      0:[0-7][0145][0145]) : ;;
      *) ilog "数据目录权限 ${_dmeta:-未知} 未修正到私有值，继续安装（不改动现有内容）" ;;
    esac ;;
esac
# 原有 install.log 可能是用户文件或链接，保留不动。只追加可识别的私有新日志。
_ILOG=$DATA_DIR/install.log.v2; _ILOG_OK=0
if [ ! -e "$_ILOG" ] && [ ! -L "$_ILOG" ]; then
  (umask 077; set -C; printf '%s\n' '# netclean-install-log-v2' > "$_ILOG") 2>/dev/null || :
fi
if [ ! -L "$_ILOG" ] && [ -f "$_ILOG" ] && [ -r "$_ILOG" ] &&
   [ "$(stat -c '%u:%a:%h' "$_ILOG" 2>/dev/null)" = 0:600:1 ] &&
   [ "$(head -n 1 "$_ILOG" 2>/dev/null)" = '# netclean-install-log-v2' ]; then
  _ilog_size=$(stat -c %s "$_ILOG" 2>/dev/null) || _ilog_size=
  case "$_ilog_size" in ''|*[!0-9]*|???????*) : ;; *) [ "$_ilog_size" -le 1048576 ] && _ILOG_OK=1 ;; esac
fi
ilog() { [ "$_ILOG_OK" = 1 ] && echo "[$(date '+%F %T')] $*" >> "$_ILOG" 2>/dev/null || :; }
ilog "=== 开始安装 v3.9.171 测试版 ==="
ilog "MODPATH=$MODPATH KSU=$KSU APATCH=$APATCH MAGISK=$MAGISK_VER"
ui_print "========================================"
ui_print " 净网 · 去广告  v3.9.171 测试版"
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
# Snapshot the distinct active rules before the manager promotes the staged
# module. If the manager installs in-place or the old rules cannot be read,
# do not pass the incoming defaults off as the user's previous configuration.
if ADB_DATA="$DATA_DIR" sh "$MODPATH/scripts/pathlock.sh" exclude-install /data/adb/modules/ksu_adblock "$_pl_install_kind"; then
  ilog '路径锁定排除名单已确认'
else
  ui_print '! 未能确认旧路径锁定排除名单；保留现有锁定和记录，暂不新增锁定。请在 WebUI 核查排除名单。'
  ilog '路径锁定排除名单未确认；不自动采用包内默认值'
fi
queue_rebuild_pending() {
  _qp=$DATA_DIR/rebuild.pending; _qv=$1
  case "$_qv" in missing) : ;; ''|*[!0-9]*|???????????*) return 1 ;; esac
  [ ! -L "$_qp" ] || return 1
  if [ -e "$_qp" ]; then
    [ -f "$_qp" ] && [ -r "$_qp" ] || return 1
    _qs=$(stat -c %s "$_qp" 2>/dev/null) || return 1
    case "$_qs" in ''|*[!0-9]*|???*) return 1 ;; esac
    [ "$_qs" -le 64 ] || return 1
    # An existing valid request can trigger the current generation; never
    # truncate, rewrite or delete it just to change its textual reason.
    awk 'NR==1 && ($0=="missing" || $0 ~ /^[0-9]+$/) && length($0)<=10 {next} {bad=1} END{if(NR!=1 || bad)exit 1}' "$_qp" 2>/dev/null
    return $?
  fi
  (umask 077; set -C; printf '%s\n' "$_qv" > "$_qp") 2>/dev/null
}
inspect_existing_full_rules() {
  _if=$DATA_DIR/hosts.full
  [ ! -L "$_if" ] || return 1
  if [ ! -e "$_if" ]; then
    [ -d "$DATA_DIR" ] && [ -r "$DATA_DIR" ] && [ -x "$DATA_DIR" ] || return 1
    echo 0; return 0
  fi
  [ -f "$_if" ] && [ -r "$_if" ] || return 1
  _ic=$(grep -c '^0\.0\.0\.0' "$_if" 2>/dev/null); _ir=$?
  [ "$_ir" -le 1 ] || return 1
  case "$_ic" in ''|*[!0-9]*|?????????*) return 1 ;; esac
  echo "$_ic"
}
install_copy_full_rules() {
  _isrc=$DATA_DIR/hosts.full; _idir=$MODPATH/system/etc; _itarget=$_idir/hosts
  for _iflag in disabled paused suspended; do
    [ ! -e "$DATA_DIR/$_iflag" ] && [ ! -L "$DATA_DIR/$_iflag" ] || return 1
  done
  [ -f "$_isrc" ] && [ ! -L "$_isrc" ] && [ -r "$_isrc" ] &&
    [ -d "$_idir" ] && [ ! -L "$_idir" ] && [ ! -L "$_itarget" ] || return 1
  if [ -e "$_itarget" ] && [ ! -f "$_itarget" ]; then return 1; fi
  _itmp=$(umask 077; mktemp "$_idir/.hosts-install.XXXXXXXX") || return 1
  if cp "$_isrc" "$_itmp" && cmp -s "$_isrc" "$_itmp" && chmod 644 "$_itmp" &&
     [ ! -L "$_itarget" ] && { [ ! -e "$_itarget" ] || [ -f "$_itarget" ]; } &&
     mv -fT "$_itmp" "$_itarget"; then return 0; fi
  rm -f "$_itmp"
  return 1
}
install_rules_state() {
  # The module manager may mount the packaged hosts before service.sh runs.
  # Don't put blocking rules in that file when the user's switch is off.
  for _iflag in disabled paused suspended; do
    if [ -L "$DATA_DIR/$_iflag" ] || [ -e "$DATA_DIR/$_iflag" ]; then
      echo inactive; return
    fi
  done
  _icount=$(inspect_existing_full_rules) || { echo unknown; return; }
  if [ "$1" = 1 ]; then echo "upgrade $_icount"
  elif [ -f "$DATA_DIR/hosts.full" ]; then echo "preserve $_icount"
  else echo fresh
  fi
}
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
      { printf '#ksu-sources-schema=1\n'; cat "$MODPATH/rules/sources.default"; } > "$DATA_DIR/sources.install.$$" 2>/dev/null && \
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
if [ -f "$DATA_DIR/firewall.managed.state" ]; then
  ADB_DATA="$DATA_DIR" sh "$MODPATH/scripts/firewall_managed.sh" reset-removed >/dev/null 2>&1 ||
    ui_print '! 新版防火墙状态未确认，未自动覆盖'
fi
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

_rules_state=$(install_rules_state "$_has_rules")
case "$_rules_state" in
inactive)
  ui_print '- 暂停、关停或标记状态未知：保留规则副本，不把拦截规则写入待挂载文件'
  ;;
unknown)
  ui_print '! 旧规则副本不可确认，已保留；未自动生成或复制，请人工核查'
  ilog '旧规则副本状态未知；未修改或复制'
  ;;
'preserve '*)
  _cnt=${_rules_state#preserve }
  if [ -s "$DATA_DIR/hosts.full" ] && install_copy_full_rules; then
    ui_print "- 已带入现有规则 ${_cnt} 条；源缓存缺失，不自动用基础规则覆盖"
  else
    ui_print '- 已保留原规则文件；没有可安全带入的规则，未自动重建'
  fi
  ;;
'upgrade '*)
  ui_print "- 检测到已有规则，保留现有配置（不用重新下载）"
  ui_print "  · 已下载源：$(ls "$DATA_DIR"/lists/*.txt 2>/dev/null | wc -l | tr -d ' ') 个"
  _cnt=${_rules_state#upgrade }
  [ "$_cnt" -gt 0 ] && ui_print "  · 现有规则约 ${_cnt} 条"
  # 老版本（含原版 v2.5）可能没有 hosts.full：只有模板会被一直挂着（0 条规则），
  # 用已下载的源离线重建一份（不联网，几秒），酷安用户实测踩过这个坑
  if [ "$_cnt" -lt 10 ]; then
    # 同上：不在安装期重建，排后台。首装时源很少（几乎没下载），后台几秒就完
    if queue_rebuild_pending missing; then
      ui_print "- 规则副本缺失，已保留后台重建请求（重启后尝试生成）"
    else
      ui_print "! 旧待处理标记状态未知，已保留；请手动检查并重建规则"
    fi
  fi
  # 规则的「生成逻辑」升级了（脚本里记着 BUILDREV）：旧版生成的规则副本不会自己变
  # （v3.9.83：强制拦截域名会被旧的白名单逻辑放行），不重建的话要等下次更新规则才换。
  # 和上一步一样只用已下载的源离线重建，不联网；规则多的话要几十秒
  _brev=$(grep -m1 '^BUILDREV=' "$MODPATH/scripts/adblock.sh" 2>/dev/null | cut -d= -f2)
  _install_built=0
  if [ "$_cnt" -ge 10 ] && [ -n "$_brev" ] && [ "$(cat "$DATA_DIR/build.rev" 2>/dev/null)" != "$_brev" ]; then
    # If the manager mounts our file before service.sh, an install-time build
    # avoids binding a previous generation. Offline sources and the coverage
    # guard are used; user settings and the current mount are not replaced.
    _previous_rev=
    if [ -f "$DATA_DIR/build.rev" ] && [ ! -L "$DATA_DIR/build.rev" ]; then
      _previous_rev=$(awk 'NR==1 && $0~/^[0-9]+$/ && length($0)<=10 {print;next} {exit 1} END {if(NR!=1)exit 1}' "$DATA_DIR/build.rev" 2>/dev/null) || _previous_rev=
    fi
    if [ -n "$_previous_rev" ] && awk -v a="$_previous_rev" -v b="$_brev" 'BEGIN{exit !(a+0>b+0)}'; then
      ui_print '! 已有规则来自较新版本，保留，不自动降级'
    elif [ "$_wl_init_ok" = 1 ]; then
      ui_print '- 保留原规则源开关，离线生成新版规则；缺少可用缓存时保留旧规则'
      if ADB_DATA="$DATA_DIR" ADB_HOSTS="$MODPATH/system/etc/hosts" ADB_NO_MOUNT=1 ADB_UPGRADE_RULES=1 \
        sh "$MODPATH/scripts/adblock.sh" rebuild >/dev/null 2>&1 &&
        [ "$(cat "$DATA_DIR/build.rev" 2>/dev/null)" = "$_brev" ] &&
        install_copy_full_rules &&
        cmp -s "$DATA_DIR/hosts.full" "$MODPATH/system/etc/hosts"; then
        _install_built=1
        ui_print '- 新规则已写入模块，当前挂载未改动，重启后自检'
      else
        ui_print '! 新规则未通过校验或未完整写入；不把基础规则当作升级结果'
      fi
    else
      ui_print '! 初始化未确认，未自动覆盖旧规则'
    fi
  else
    ui_print "- 规则生成逻辑未变，无需重建"
  fi
  # 不原地改写旧完整副本：它可能仍被挂载或被其他文件共享 inode。
  if [ "$_cnt" -ge 10 ] && [ "$(head -n1 "$DATA_DIR/hosts.full" 2>/dev/null)" != "# ksu_adblock" ]; then
    ui_print "! 旧规则副本没有模块标记，已保留原文件；重建后再核查"
  fi
  # 把完整规则副本带进模块：重启后 KSU 挂的 就是完整规则
  if [ "$_install_built" != 1 ] && [ "$_cnt" -ge 10 ] && [ -s "$DATA_DIR/hosts.full" ]; then
    if install_copy_full_rules; then
      if [ -f "$DATA_DIR/rebuild.pending" ]; then
        ui_print "- 已带入现有规则 ${_cnt} 条（重启后尝试用新逻辑重生成）"
      else
        ui_print "- 已带入现有规则 ${_cnt} 条；重启后请核查挂载状态"
      fi
    else
      ui_print "! 无法安全复制旧规则，原副本已保留；请在重启后核查"
    fi
  fi
  ui_print "- 升级后如规则未变，无需重新下载"
  ;;
fresh)
  ui_print "- 首次安装：生成内置基础规则（离线可用，约 190 条，只需几秒）…"
  # 首装规则少（只有内置 259 条），同步跑完很快，不必延到后台。
  # 真正慢的是「老用户 17 万条 + BUILDREV 变更」那种，已改为开机后台（见上面分支）。
  if ADB_DATA="$DATA_DIR" ADB_NO_MOUNT=1 sh "$MODPATH/scripts/adblock.sh" rebuild >/dev/null 2>&1 && install_copy_full_rules; then
    ui_print "  · 规则文件已生成，实际挂载仍需确认"
  else
    _wl_init_ok=0
    ilog "rebuild(首装) 失败或超时"
    ui_print "  ! 规则生成未完成，请检查日志；不能视为已生效"
  fi
  ui_print "- 说明：内置只有基础规则，不含广告大表。"
  ui_print "  请打开 WebUI 点「下载最新规则」联网下载完整规则"
  ui_print "  （约 20 个源，视网络 1~3 分钟，界面会显示进度，请勿退出）"
  ;;
*) ui_print '! 规则状态不可确认，未自动生成' ;;
esac
if [ "$KSU" = true ] && [ "$APATCH" != true ]; then
  ui_print "- 提示：KernelSU 未启用「元模块」时不自动挂载模块文件；"
  ui_print "  本模块会尝试挂载 hosts；归属不明的现有挂载可能阻止生效"
fi
ui_print "========================================"
ui_print " 安装完成"
if [ "$_wl_init_ok" != 1 ]; then
  ui_print " ! 安装文件已复制，但白名单或规则生成未确认；请先核查再使用"
fi
ui_print ""
ui_print " 下一步（重启后）："
ui_print "  1. 重启手机（或点模块页的「打开」进 WebUI）"
ui_print "  2. 按需下载规则，已有规则和配置会尽量保留"
ui_print "  3. 点「一键自检」核查结果与警告；自检不能证明实际广告拦截"
ui_print ""
ui_print " 常用功能："
ui_print "  · 临时暂停：尝试暂停并按时恢复；未知挂载可能阻止操作"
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
