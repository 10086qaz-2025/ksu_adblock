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
#   report.sh               → 写到 Download 目录下的独立文件
#   report.sh share         → 写独立文件并直接拉起系统分享面板
#   report.sh /tmp/x.txt    → 指定输出
SHARE=0
OUT="/sdcard/Download/ksu_adblock_report_$(date '+%Y%m%d_%H%M%S' 2>/dev/null)_$$.txt"
case "${1:-}" in
  '') ;;
  share) SHARE=1 ;;
  *) OUT=$1 ;;
esac
[ "${2:-}" = "share" ] && SHARE=1
case "$OUT" in /*) ;; *) OUT="/sdcard/Download/$OUT" ;; esac

# 同一进程持有创建的描述符直至报告写完；遇已有目标时拒绝，不自动另寻目标。
# 依赖 shell noclobber 与目标文件系统的语义，不能防御恶意并发路径替换。
(
umask 077
set -C
# 拒绝已存在的任何对象；这不是对恶意并发替换的原子防护。
if [ -e "$OUT" ] || [ -L "$OUT" ]; then
  echo '报告目标已存在，拒绝覆盖' >&2
  exit 1
fi
exec 3>"$OUT" || exit 1
set +C
_sz() {
  [ -f "$1" ] && [ -r "$1" ] || { echo 未知; return; }
  _size=$(du -k "$1" 2>/dev/null) || { echo 未知; return; }
  _size=${_size%%[!0-9]*}
  case "$_size" in ''|*[!0-9]*) echo 未知 ;; *) echo "$_size" ;; esac
}
# 只读、有限大小；缺失、读取错误和过大的文件都不能当作零。
_count() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || { echo 未知; return; }
  _bytes=$(stat -c %s "$1" 2>/dev/null) || _bytes=
  case "$_bytes" in ''|*[!0-9]*|?????????*) echo 未知; return ;; esac
  [ "$_bytes" -le 33554432 ] || { echo 未知; return; }
  _n=$(awk -v pat="$2" 'BEGIN {n=0} $0 ~ pat {n++} END {print n}' "$1" 2>/dev/null) || _n=未知
  case "$_n" in ''|*[!0-9]*|?????????*) echo 未知 ;; *) echo "$_n" ;; esac
}
_xsof_records() {
  _f=$DATA/system_applied.txt
  [ -f "$_f" ] && [ ! -L "$_f" ] && [ -r "$_f" ] || { echo 未知; return; }
  _bytes=$(stat -c %s "$_f" 2>/dev/null) || _bytes=
  case "$_bytes" in ''|*[!0-9]*|???????*) echo 未知; return ;; esac
  [ "$_bytes" -le 1048576 ] || { echo 未知; return; }
  _summary=$(awk '/^xsof:(default|enabled):/{modern++;next} /^xsof:/{legacy++} END{print (legacy+0) "|" (modern+0)}' "$_f" 2>/dev/null) || _summary=
  case "$_summary" in *'|'*) _old=${_summary%%"|"*}; _new=${_summary#*"|"} ;; *) echo 未知; return ;; esac
  case "$_old:$_new" in *[!0-9:]*|:*|*:) echo 未知 ;; *) echo "旧或不明=$_old 新格式=$_new" ;; esac
}
_presence() {
  _p=$1; _parent=${_p%/*}
  [ -d "$_parent" ] && [ ! -L "$_parent" ] && [ -r "$_parent" ] && [ -x "$_parent" ] || { echo 未知; return; }
  if [ -L "$_p" ]; then echo 未知; elif [ -e "$_p" ]; then echo 存在; else echo 未发现; fi
}
_rebuild_entry_summary() {
  _script=$MODDIR/scripts/rebuild_ack.sh
  [ -f "$_script" ] && [ ! -L "$_script" ] && [ -r "$_script" ] || { echo 未知; return; }
  _ack=$(sh "$_script" summary 2>/dev/null) || { echo 未知; return; }
  [ "${#_ack}" -le 128 ] || { echo 未知; return; }
  [ "$_ack" = 'rebuild_ack=none' ] && { echo 无记录; return; }
  _parsed=$(printf '%s\n' "$_ack" | awk -F= '
    NR==1 && $1=="rebuild_ack_jobs" && $2 ~ /^[0-9]+$/ {jobs=$2; next}
    NR==2 && $1=="rebuild_ack_entered" && $2 ~ /^[0-9]+$/ {entered=$2; next}
    NR==3 && $1=="rebuild_ack_unconfirmed" && $2 ~ /^[0-9]+$/ {pending=$2; next}
    {bad=1}
    END {if (NR==3 && !bad && jobs<=64 && entered+pending==jobs) printf "%d|%d|%d",jobs,entered,pending; else exit 1}
  ' 2>/dev/null) || _parsed=
  case "$_parsed" in ''|*[!0-9'|']*) echo 未知 ;; *) echo "$_parsed" ;; esac
}
_boot_marker_presence() {
  _rb_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || _rb_boot=
  printf '%s\n' "$_rb_boot" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' || { echo 未知; return; }
  case "$1" in
    auto) _presence "$DATA/.rebuild-auto-attempt.$_rb_boot" ;;
    old) _presence "$DATA/.autoheal.tried.$_rb_boot" ;;
    *) echo 未知 ;;
  esac
}
_boot_safety_summary() {
  _bs=$DATA/boot-safety.v1
  if [ ! -e "$_bs" ] && [ ! -L "$_bs" ]; then
    [ -d "$DATA" ] && [ ! -L "$DATA" ] && [ -r "$DATA" ] && [ -x "$DATA" ] && { echo 未初始化; return; }
    echo 未知; return
  fi
  [ -f "$_bs" ] && [ ! -L "$_bs" ] && [ -r "$_bs" ] &&
    [ "$(stat -c '%u:%a:%h:%s' "$_bs" 2>/dev/null)" = 0:600:1:39 ] || { echo 未知; return; }
  _bs_line=$(cat "$_bs" 2>/dev/null) || { echo 未知; return; }
  _bs_boot=${_bs_line% *}; _bs_count=${_bs_line##* }
  printf '%s\n' "$_bs_boot" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || { echo 未知; return; }
  case "$_bs_count" in 0|1|2|3) : ;; *) echo 未知; return ;; esac
  [ "$_bs_line" = "$_bs_boot $_bs_count" ] || { echo 未知; return; }
  _bs_now=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || { echo 未知; return; }
  printf '%s\n' "$_bs_now" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || { echo 未知; return; }
  if [ "$_bs_now" = "$_bs_boot" ]; then echo "本次启动有效|计数=$_bs_count"; else echo 上一启动周期; fi
}
_buildrev_summary() {
  _want=; _cur=
  if [ -f "$MODDIR/scripts/adblock.sh" ] && [ ! -L "$MODDIR/scripts/adblock.sh" ] && [ -r "$MODDIR/scripts/adblock.sh" ]; then
    _want=$(awk '/^BUILDREV=[0-9]+$/ {n++;v=substr($0,10)} END{if(n==1 && length(v)<=10) print v}' "$MODDIR/scripts/adblock.sh" 2>/dev/null) || _want=
  fi
  if [ -f "$DATA/build.rev" ] && [ ! -L "$DATA/build.rev" ] && [ -r "$DATA/build.rev" ]; then
    _cur=$(awk 'NR==1 && /^[0-9]+$/ && length($0)<=10 {print;next} {exit 1} END{if(NR!=1)exit 1}' "$DATA/build.rev" 2>/dev/null) || _cur=
  fi
  case "$_want:$_cur" in
    :*) echo 未知 ;;
    *:) echo "期望 $_want，当前未知" ;;
    *) if [ "$_want" = "$_cur" ]; then echo "一致（$_cur）"; else echo "不一致（当前 $_cur，期望 $_want）"; fi ;;
  esac
}
# 只输出固定的失败类别，不输出日志原文、来源名或网址。
_failure_category() {
  _f=$1
  if [ ! -e "$_f" ] && [ ! -L "$_f" ]; then echo 无日志; return; fi
  [ -f "$_f" ] && [ ! -L "$_f" ] && [ -r "$_f" ] || { echo 未知; return; }
  _bytes=$(stat -c %s "$_f" 2>/dev/null) || _bytes=
  case "$_bytes" in ''|*[!0-9]*|?????????*) echo 未知; return ;; esac
  [ "$_bytes" -le 33554432 ] || { echo 未知; return; }
  _cat=$(awk '
    BEGIN{rank=0; cat="未发现已知失败"}
    function hit(r,c){ if(r>=rank){rank=r; cat=c} }
    /build-lock-timeout|重建锁被占用|重建锁.*遗留/ {hit(10,"重建锁被占用或遗留")}
    /白名单事务未完成/ {hit(10,"白名单事务未完成")}
    /升级离线来源缺失/ {hit(10,"升级时缺少已启用来源缓存")}
    /规则目标状态未知/ {hit(10,"规则目标状态未知")}
    /规则源历史状态未知/ {hit(10,"规则源历史状态未知")}
    /规则临时目录不可信/ {hit(10,"规则临时目录不可信")}
    /规则临时目录含未知残留/ {hit(10,"规则临时目录含未知残留")}
    /guard_blocked=1|已拒绝覆盖/ {hit(9,"规则骤降护栏阻止")}
    /规则源配置异常|规则源配置不可确认/ {hit(9,"规则源配置异常")}
    /规则目标状态未知|规则源历史状态未知|规则临时目录不可信|规则临时目录含未知残留/ {hit(8,"规则状态或临时目录异常")}
    /规则来源读取失败|规则来源读取或规范化失败|规则源例外读取失败|规则来源文件不可确认|规则来源状态未知/ {hit(8,"规则来源读取或规范化失败")}
    /挂载归属未知|挂载源状态未知|旧挂载卸载未确认|挂载失败|mount-failed|mount failed|failed [(]mount[)]/ {hit(8,"挂载失败或归属未知")}
    /UPDATE_FAILED: 下载失败|下载失败|下载超时/ {hit(7,"下载失败")}
    /UPDATE_FAILED: 规则生成失败|rebuild-failed|规则生成失败|重建失败|rebuild: failed|failed [(]rebuild[)]/ {hit(6,"规则生成或重建失败")}
    /UPDATE_FAILED/ {hit(4,"其他更新失败")}
    /失败|failed|error|错误/ {hit(2,"其他失败（未识别）")}
    END{print cat}
  ' "$_f" 2>/dev/null) || _cat=未知
  echo "$_cat"
}
_guard_summary() {
  [ -f "$DATA/guard.log" ] && [ ! -L "$DATA/guard.log" ] && [ -r "$DATA/guard.log" ] || { echo 未知; return; }
  _size=$(stat -c %s "$DATA/guard.log" 2>/dev/null) || _size=
  case "$_size" in ''|*[!0-9]*|???????*) echo 未知; return ;; esac
  [ "$_size" -le 1048576 ] || { echo 未知; return; }
  _summary=$(awk -v kind="$1" '
    BEGIN {n=0; last="无"}
    (kind=="start" && $0 ~ /^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9] 后台启动提交失败：/) ||
    (kind=="heal" && $0 ~ /^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9] 规则自愈失败：/) ||
    (kind=="heal_unknown" && $0 ~ /^[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9] 规则自愈状态未知：/) {n++; last=substr($0,1,14)}
    END {print n "|" last}
  ' "$DATA/guard.log" 2>/dev/null) || _summary=未知
  case "$_summary" in *[!0-9'|'\ :无-]*|'') echo 未知 ;; *) echo "$_summary" ;; esac
}
# 界面只传固定事件编码。二次白名单映射后输出，不接受任意提示原文。
# 只读发现真实守护进程：pid 文件被清掉时报告过去只剩「未知」，看不出
# 旧进程其实还在。按命令行精确比对脚本路径，只输出「进程可发现 / 未发现 / 未知」，
# 不输出 pid、命令行、路径、包名或网址。
_daemon_scan() { # <脚本文件名>
  _ds_path=$MODDIR/scripts/$1
  _ds_cands=$(grep -l -e "$1" /proc/[0-9]*/cmdline 2>/dev/null); _ds_rc=$?
  case "$_ds_rc" in 0|1) ;; *) echo 未知; return ;; esac
  _ds_n=0
  for _ds_f in $_ds_cands; do
    _ds_p=${_ds_f#/proc/}; _ds_p=${_ds_p%/cmdline}
    case "$_ds_p" in ''|*[!0-9]*) continue ;; esac
    [ "$_ds_p" != "$$" ] || continue
    _ds_st=; { IFS= read -r _ds_st < "/proc/$_ds_p/stat"; } 2>/dev/null || continue
    _ds_st=${_ds_st##*) }; set -f; set -- $_ds_st; set +f
    case "${1:-}" in Z|X|'') continue ;; esac
    _ds_args=$(tr '\000' '\n' < "$_ds_f" 2>/dev/null) || continue
    printf '%s\n' "$_ds_args" | grep -qxF -e "$_ds_path" || continue
    _ds_n=$((_ds_n + 1))
  done
  [ "$_ds_n" -gt 0 ] && echo "进程可发现（$_ds_n 个候选，仅瞬时）" || echo 未发现
}
# 截止时间与是否已到期（只有数字秒，不输出其他内容）
_suspend_deadline() {
  _sd_now=$(date +%s)
  [ -f "$DATA/suspended" ] || { echo 无; return; }
  _sd_u=$(cat "$DATA/suspend.until" 2>/dev/null) || { echo 未知; return; }
  case "$_sd_u" in ''|*[!0-9]*|????????????*) echo 未知; return ;; esac
  if [ "$_sd_now" -ge "$_sd_u" ]; then echo 已到期; else echo 未到期; fi
}
_ui_diagnostic() {
  case "${UI_DIAG_STATE:-unavailable}" in
    disabled) echo '  用户已关闭操作记录'; return ;;
    not_decided) echo '  尚未选择是否开启，未记录'; return ;;
    unavailable) echo '  操作记录不可用或未提供'; return ;;
    available) ;;
    *) echo '  操作记录状态无效'; return ;;
  esac
  _encoded=${UI_DIAG_B64:-}
  if [ -z "$_encoded" ]; then echo '  已开启，暂无记录'; return; fi
  case "$_encoded" in *[!A-Za-z0-9+/=]*) echo '  操作记录格式无效'; return ;; esac
  if [ "${#_encoded}" -gt 32768 ]; then echo '  操作记录过大，未附带'; return; fi
  _decoded=$(printf '%s' "$_encoded" | base64 -d 2>/dev/null) || { echo '  操作记录解码失败'; return; }
  _safe=$(printf '%s\n' "$_decoded" | awk -F '\t' '
    BEGIN {
      feature["verify"]="自检"; feature["update"]="更新"; feature["repair"]="修复";
      feature["tEn"]="拦截开关"; feature["tAuto"]="自动更新"; feature["bMount"]="立即生效";
      feature["bReb"]="重新生成"; feature["bRoll"]="恢复上次规则"; feature["bSuspend"]="暂停设置";
      feature["pLite"]="轻量规则"; feature["pBal"]="均衡规则"; feature["pStrong"]="强力规则";
      feature["pBrand"]="系统广告规则"; feature["pDef"]="恢复默认规则"; feature["bStReset"]="重置统计";
      feature["bCheckFix"]="检查并修复"; feature["bCheckFixDismiss"]="清除检查提示";
      feature["bProbe"]="测试下载线路"; feature["sMon"]="保存并扫描"; feature["bScan"]="重新扫描";
      feature["bBulkS"]="批量拦截高置信"; feature["bBulkAll"]="批量拦截全部"; feature["bUnAll"]="撤销全部学习";
      feature["bUndo"]="撤销上一步学习"; feature["plOn"]="开启路径锁定"; feature["plOff"]="关闭路径锁定";
      feature["plExSave"]="保存路径排除名单"; feature["bShare"]="生成并分享反馈"; feature["bReport"]="生成反馈文件";
      feature["srcToggle"]="展开规则源"; feature["srcSync"]="同步规则源"; feature["cAdd"]="添加自定义源";
      feature["sourceChange"]="规则源开关"; feature["appChoice"]="应用列表选择";
      feature["tAutoLearn"]="自动学习开关"; feature["skipToggle"]="开屏跳过开关";
      feature["apkInstall"]="安装开屏组件"; feature["apkUninstall"]="卸载开屏组件"; feature["sSkip"]="保存开屏应用";
      feature["sEnable"]="开启缓存锁定"; feature["sDisable"]="关闭缓存锁定"; feature["sApply"]="立即锁定缓存";
      feature["sDisc"]="扫描缓存候选"; feature["sApps"]="保存排除应用"; feature["fwOn"]="开启防火墙";
      feature["fwOff"]="关闭防火墙"; feature["sWl"]="保存白名单"; feature["sBl"]="保存黑名单";
      feature["bImp"]="导入规则集"; feature["srcSwitch"]="切换规则来源"; feature["bPwReset"]="重置省电设置";
      feature["sysOff"]="关闭系统广告"; feature["sysOn"]="恢复系统广告"; feature["xsofOff"]="停用 XSOF";
      feature["xsofOn"]="恢复 XSOF"; feature["xsofPurge"]="清空 XSOF 行为库";
      level["intent"]="点击意图，非执行结果"; level["confirmed"]="命令结果已确认";
      level["attention"]="已返回但需关注"; level["unknown"]="结果未确认";
      toast["completed"]="已完成"; toast["cancelled"]="已取消"; toast["operation_failed"]="操作失败";
      toast["generated"]="已生成"; toast["report_generated"]="反馈报告已生成"; toast["report_failed"]="报告生成失败";
      toast["verify_incomplete"]="自检未完成，请检查输出"; toast["verify_warning"]="自检完成，有警告项";
      toast["rules_generated"]="规则已生成，请核查挂载及实际状态"; toast["settings_saved"]="设置已保存，等待后台读取";
      toast["mount_unfinished"]="挂载未完成，请核查挂载归属"; toast["mount_unknown"]="挂载结果未知，请核查";
      toast["blocking_unknown"]="拦截状态未知，未执行挂载"; toast["blocking_disabled"]="拦截开关未开启；未执行挂载";
      toast["update_unknown"]="更新结果未知，请查看日志；任务可能仍在运行";
      toast["update_unfinished"]="更新未完成；规则可能已部分改变，请查看日志";
      toast["update_incomplete"]="更新结果不完整，请查看日志并检查当前状态";
      toast["update_partial_download"]="部分规则源下载失败，可能保留了旧规则；请查看日志";
      toast["update_busy"]="已有更新任务或更新锁，请检查后再操作";
      toast["update_exception"]="更新结果未知，任务可能仍在运行或已部分改变；请查看日志和状态";
      toast["source_sync_failed"]="同步失败，请重试"; toast["source_stale"]="规则源状态已过期，请先同步";
      toast["app_list_stale"]="应用列表未同步或已过期，请先同步"; toast["suspend_unknown"]="暂停状态未知，未执行操作";
      toast["suspend_unfinished"]="暂停未完成，标记可能已更改；请核查挂载和跳过组件状态";
      toast["suspend_mount_failed"]="已记录暂停，但挂载没能卸掉，拦截仍在生效";
      toast["component_sync_failed"]="组件已安装，但规则同步失败，请稍后重试";
      toast["component_icon_unknown"]="组件已安装，桌面图标隐藏未确认";
      toast["component_signature_incompatible"]="签名不一致，旧组件已保留；处理前请备份并确认卸载会清除数据和授权";
      toast["firewall_enable_protected"]="保护模式：规则归属未知，暂不自动启用";
      toast["firewall_disable_protected"]="保护模式：原规则和备份保留，请人工核查";
      toast["firewall_backend_missing"]="本机没有可用的防火墙后端（iptables / nft 都不行）";
      toast["verify_problem"]="自检发现需要处理的问题，见下方输出"; toast["verify_needs_check"]="自检完成；未实测项目仍需核查";
      toast["prefix_operation_failed"]="操作失败（详情已隐藏）"; toast["prefix_install_failed"]="安装失败（详情已隐藏）";
      toast["prefix_switch_failed"]="切换失败（详情已隐藏）"; toast["prefix_restore_failed"]="恢复失败（详情已隐藏）";
      toast["prefix_save_failed"]="保存失败（详情已隐藏）"; toast["prefix_enable_failed"]="开启失败（详情已隐藏）";
      toast["prefix_disable_failed"]="关闭或恢复失败（详情已隐藏）"; toast["prefix_xsof_failed"]="XSOF 操作失败（详情已隐藏）";
      toast["prefix_partial_settings"]="部分设置失败（详情已隐藏）"; toast["prefix_clean_unknown"]="清理未确认（详情已隐藏）";
      toast["prefix_unlock_failed"]="部分路径解锁失败（详情已隐藏）"; toast["prefix_brand_pending"]="品牌源已保存但规则未确认生效（详情已隐藏）";
      toast["repair_unfinished"]="修复未完成或结果无法确认，可能已部分改变。";
      toast["repair_mount_explanation"]="本次修复没有执行：系统里的 hosts 可能仍被旧文件或其他模块占用，当前无法安全确认来源。为避免影响其他模块，没有强行移除它。可以重启后再次自检；如果仍不一致，请反馈下方详细输出。";
      toast["path_lock_unfinished"]="锁定未完成，记录已保留，请查看状态";
      toast["skip_policy_failed"]="跳过策略操作失败或状态未确认，可能已部分改变；未修改无障碍授权，请检查";
      toast["skip_on_authorized"]="开屏跳过策略已开启；无障碍授权：已授权，请确认服务运行";
      toast["skip_off_authorized"]="开屏跳过策略已关闭；无障碍授权：已关闭授权，请检查";
      toast["skip_on_unconfirmed"]="开屏跳过策略已开启；无障碍授权：授权操作未确认，请检查";
      toast["skip_off_unconfirmed"]="开屏跳过策略已关闭；无障碍授权：授权操作未确认，请检查";
      toast["skip_on_unknown"]="开屏跳过策略已开启；无障碍授权：授权操作结果未知，请检查";
      toast["skip_off_unknown"]="开屏跳过策略已关闭；无障碍授权：授权操作结果未知，请检查";
      toast["dynamic_hidden"]="动态提示已隐藏"; toast["dynamic_hidden_ok"]="动态提示已隐藏（普通）";
      toast["dynamic_hidden_warn"]="动态提示已隐藏（警告）"; toast["dynamic_hidden_bad"]="动态提示已隐藏（错误）";
      toast["dynamic_hidden_other"]="动态提示已隐藏（其他）";
    }
    NF!=3 || NR>200 || length($1)!=24 || $1 !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][.][0-9][0-9][0-9]Z$/ {bad=1; next}
    $2=="ACTION" {if(split($3,a,":")!=2 || !(a[1] in feature) || !(a[2] in level)){bad=1;next} print "  " $1 " " feature[a[1]] "：" level[a[2]]; next}
    $2=="TOAST" {if(!($3 in toast)){bad=1;next} print "  " $1 " 提示：" toast[$3]; next}
    {bad=1}
    END {if(bad || NR==0) exit 1}
  ') || { echo '  操作记录格式无效，未附带'; return; }
  printf '%s\n' "$_safe"
  echo '  仅覆盖已接入的操作和固定提示；动态内容已隐藏，时间为 UTC。'
}
# 与 adblock.sh brand 的判断顺序一致；属性读取失败时不猜测品牌。
_report_brand() {
  _miui=$(getprop ro.miui.ui.version.name 2>/dev/null) || return 1
  [ -z "$_miui" ] || { echo xiaomi; return; }
  _brand=$(getprop ro.product.brand 2>/dev/null) || return 1
  _brand=$(printf '%s' "$_brand" | tr 'A-Z' 'a-z')
  case "$_brand" in
    xiaomi|redmi|poco|blackshark) echo xiaomi; return ;;
    honor) echo huawei; return ;;
    realme|oneplus) echo oppo; return ;;
    iqoo) echo vivo; return ;;
  esac
  _manufacturer=$(getprop ro.product.manufacturer 2>/dev/null) || return 1
  _manufacturer=$(printf '%s' "$_manufacturer" | tr 'A-Z' 'a-z')
  case "$_manufacturer" in
    xiaomi*|redmi*|poco*|blackshark*) echo xiaomi ;;
    huawei*|honor*) echo huawei ;;
    oppo*|realme*|oneplus*) echo oppo ;;
    vivo*|iqoo*) echo vivo ;;
    samsung*) echo samsung ;;
  esac
}
# 在 sources 命令可能初始化文件之前采集；缺失和无法确认读取须区分。
_force_count=未知
_force_file=$DATA/force_block.txt
if [ ! -e "$_force_file" ] && [ ! -L "$_force_file" ]; then
  [ -d "$DATA" ] && [ -r "$DATA" ] && [ -x "$DATA" ] && _force_count=0
elif [ -f "$_force_file" ] && [ ! -L "$_force_file" ] && [ -r "$_force_file" ]; then
  _force_count=$(awk '
    BEGIN {
      wanted["flash.sec.miui.com"]=1; wanted["api.sec.miui.com"]=1
      wanted["srv.sec.miui.com"]=1; wanted["data.sec.miui.com"]=1
    }
    {
      gsub(/\r/, ""); gsub(/^[ \t]+|[ \t]+$/, "")
      if ($0 == "" || $0 ~ /^[!\[@\/]/ || $0 ~ /##|#@#|#\?#|#\$#/) next
      if ($0 ~ /^\|\|/) {
        if ($0 !~ /^\|\|[A-Za-z0-9._-]+\^(\$important)?$/) next
        d=$0; sub(/^\|\|/, "", d); sub(/\^.*/, "", d)
      } else {
        sub(/#.*/, ""); gsub(/[ \t]+$/, ""); if ($0 == "") next
        n=split($0, a, /[ \t]+/)
        if (n>=2) { if (a[1] !~ /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::)$/) next; d=a[2] } else d=a[1]
        if (d ~ /^-/) next
        sub(/^\+\./, "", d)
      }
      d=tolower(d); if (d in wanted) seen[d]=1
    }
    END { for (d in seen) count++; print count+0 }
  ' "$_force_file" 2>/dev/null) || _force_count=未知
  case "$_force_count" in 0|1|2|3|4) ;; *) _force_count=未知 ;; esac
fi
_report=$({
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
  for _f in build.rev cap; do
    _v=$(cat "$DATA/$_f" 2>/dev/null) || _v=未知
    case "$_v" in ''|*[!0-9]*|?????????*) _v=未知 ;; esac
    echo "  $_f = $_v"
  done
  echo "  开机安全记录 = $(_boot_safety_summary)（不暴露启动 ID）"
  echo
  echo "【规则状态】"
  echo "  应有规则 = $(_count "$DATA/hosts.full" '^0[.]0[.]0[.]0')"
  echo "  本进程可见规则 = $(_count /system/etc/hosts '^0[.]0[.]0[.]0')（不代表所有应用的 DNS 效果）"
  _mount=未知
  if [ -r /proc/mounts ]; then
    grep ' /system/etc/hosts ' /proc/mounts >/dev/null 2>&1; _rc=$?
    case "$_rc" in 0) _mount=已挂载 ;; 1) _mount=未挂载 ;; esac
  fi
  echo "  挂载状态 = $_mount"
  # 仅汇总当前进程命名空间的精确挂载点数量，不导出来源路径或推断所有权。
  _mount_detail=未知
  if [ -r /proc/self/mountinfo ]; then
    _mount_detail=$(awk '
      NF<10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ {bad=1; next}
      $5=="/system/etc" {etc++}
      $5=="/system/etc/hosts" {hosts++}
      END {if (!bad && NR>0) printf "%d|%d",etc,hosts; else exit 1}
    ' /proc/self/mountinfo 2>/dev/null) || _mount_detail=未知
    case "$_mount_detail" in ''|*[!0-9'|']*) _mount_detail=未知 ;; esac
  fi
  echo "  本进程精确挂载点数（system/etc|hosts） = $_mount_detail（不含上层覆盖或其他命名空间）"
  _compare=未知
  if [ -f "$DATA/hosts.full" ] && [ -r "$DATA/hosts.full" ] && [ -f /system/etc/hosts ] && [ -r /system/etc/hosts ]; then
    cmp -s "$DATA/hosts.full" /system/etc/hosts; _rc=$?
    case "$_rc" in 0) _compare=相同 ;; 1) _compare=不同 ;; esac
  fi
  echo "  hosts.full 与系统 hosts 内容比较 = $_compare（未知含读取错误）"
  echo "  挂载归属 = 未确认（内容相同不能证明所有权）"
  # 挂载源诊断（脱敏）：只报「是否本模块路径 / 是否 //deleted / 是否只读」，
  # 不输出无关模块的完整 source 路径。这是定位「关不掉、暂停无效」的关键——
  # KSU magic mount 的挂载源是 ...hosts//deleted（旧 inode），过去没记录，
  # 导致日志看不出问题点。
  _mnt_src=未知
  if [ -r /proc/self/mountinfo ]; then
    _mnt_src=$(awk '
      NF<10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+:[0-9]+$/ {bad=1; next}
      { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
        if(!sep || sep+3>NF) {bad=1;next}
        if($5=="/system/etc/hosts") {n++; src=$4; ro=($6 ~ /^ro(,|$)/)} }
      END {
        if(bad || n!=1) exit 1
        own=0; deleted=0
        if(src ~ /\/adb\/modules\/ksu_adblock\/system\/etc\/hosts\/\/deleted$/ ||
           src ~ /\/data\/adb\/modules\/ksu_adblock\/system\/etc\/hosts\/\/deleted$/) { own=1; deleted=1 }
        else if(src ~ /\/adb\/modules\/ksu_adblock\/system\/etc\/hosts$/ ||
                src ~ /\/data\/adb\/modules\/ksu_adblock\/system\/etc\/hosts$/) { own=1 }
        printf "本模块=%s 已删除源=%s 只读=%s", (own?"是":"否"), (deleted?"是":"否"), (ro?"是":"否")
      }' /proc/self/mountinfo 2>/dev/null) || _mnt_src=未知
  fi
  echo "  挂载源（脱敏） = $_mnt_src"
  echo
  echo "【开关与状态】"
  for f in disabled paused suspended auto_update enabled \
           pathlock.enable splash.enable firewall.enable observe.enable; do
    [ -f "$DATA/$f" ] && echo "  $f = 存在"
  done
  _until=$(cat "$DATA/suspend.until" 2>/dev/null) || _until=未知
  case "$_until" in ''|*[!0-9]*|????????????*) _until=未知 ;; esac
  echo "  暂停截止 = $_until"
  echo "  暂停是否到期 = $(_suspend_deadline)（到期不代表已恢复）"
  echo "  拦截关闭标记 = $(_presence "$DATA/disabled")"
  echo "【防火墙诊断】（仅检查旧文件，不读取配置或修改规则）"
  echo "  旧启用标记 = $(_presence "$DATA/firewall.enable")"
  echo "  旧配置 = $(_presence "$DATA/firewall.conf")"
  echo "  旧备份 = $(_presence "$DATA/firewall_bak")"
  echo '  实际规则、归属与恢复状态 = 未知（标记存在不代表规则仍生效）'
  echo "【路径锁定诊断】（只检查标记与数量，不读取路径）"
  echo "  启用标记 = $(_presence "$DATA/pathlock.enable")"
  echo "  待核查标记 = $(_presence "$DATA/pathlock.pending")"
  echo "  操作锁 = $(_presence "$DATA/pathlock.lock")"
  echo "  已登记路径数 = $(_count "$DATA/pathlock_done.txt" '.')（不证明当前锁定状态）"
  echo "【开屏当前设置】（仅当前查询，不证明服务运行或跳过成功）"
  echo "  独立策略标记 = $(_presence "$DATA/skip_independent")"
  echo "  手势关闭标记 = $(_presence "$DATA/skip_feature.off")"
  _skip_ext=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
  echo "  组件关闭标记 = $(_presence "$_skip_ext/skip_off")"
  _skip_pkg=未知
  if _pkgs=$(pm list packages io.ksuadblock.skip 2>/dev/null); then
    case "$_pkgs" in 'package:io.ksuadblock.skip') _skip_pkg=已列出 ;; '') _skip_pkg=未列出 ;; esac
  fi
  echo "  组件包 = $_skip_pkg"
  _skip_auth=未知
  if _services=$(settings get secure enabled_accessibility_services 2>/dev/null); then
    case "$_services" in
      *[!a-zA-Z0-9_./:\$-]*) : ;;
      *) case ":$_services:" in
           *:io.ksuadblock.skip/io.ksuadblock.skip.SkipService:*|*:io.ksuadblock.skip/.SkipService:*) _skip_auth=已列出 ;;
           *) _skip_auth=未列出 ;;
         esac ;;
    esac
  fi
  echo "  无障碍服务设置 = $_skip_auth"
  echo
  echo "【规则来源】（序号|开关|条数；隐藏网址和名称）"
  _src_index=0
  _src_ok=0; _sources=
  if [ -f "$DATA/sources.conf" ] && [ ! -L "$DATA/sources.conf" ] && [ -r "$DATA/sources.conf" ]; then
    _sources=$(awk -F'|' '$1 ~ /^[A-Za-z0-9_-]+$/ && ($2=="0" || $2=="1") {print $1 "|" $2}' "$DATA/sources.conf" 2>/dev/null) && _src_ok=1
  fi
  if [ "$_src_ok" = 1 ]; then
    printf '%s\n' "$_sources" | while IFS='|' read -r _id _enabled; do
      [ -n "$_id" ] || continue
      _src_count=未知
      # 不解析来源 URL；只检查以安全 ID 命名的本地文件。
      _src_file=$MODDIR/rules/$_id.txt
      if [ ! -e "$_src_file" ] && [ ! -L "$_src_file" ]; then
        _src_file=$DATA/lists/$_id.txt
      fi
      _src_count=$(_count "$_src_file" '.')
      _src_index=$((_src_index+1)); printf '  来源%s|%s|%s\n' "$_src_index" "$_enabled" "$_src_count"
    done
  else echo '  未知（配置不可读取）'; fi
  echo
  _brand_id=$(_report_brand) || _brand_id=
  case "$_brand_id" in xiaomi|huawei|oppo|vivo|samsung) ;; *) _brand_id=未知 ;; esac
  _brand_switch=未知
  if [ "$_src_ok" = 1 ] && [ "$_brand_id" != 未知 ]; then
    _brand_switch=$(printf '%s\n' "$_sources" | awk -F'|' -v id="$_brand_id" '
      $1 == id { n++; value=$2 }
      END { if (n == 1 && (value == "0" || value == "1")) print value; else print "未知" }
    ') || _brand_switch=未知
    case "$_brand_switch" in 0|1) ;; *) _brand_switch=未知 ;; esac
  fi
  echo "【品牌规则诊断】"
  echo "  检测品牌ID = $_brand_id"
  echo "  该品牌规则开关 = $_brand_switch"
  echo "  仅为当前状态，不能证明升级前后变化或实际网络效果。"
  echo "  旧版预置安全域名强制名单命中条数 = $_force_count"
  echo "  仅为 force_block.txt 登记数，不代表实际拦截；手动例外、挂载和其他来源均可能影响结果。"
  echo
  echo "【已下载的规则文件】"
  _files=未知
  if [ -d "$DATA/lists" ] && [ -r "$DATA/lists" ] && [ -x "$DATA/lists" ]; then
    _files=0; for _file in "$DATA/lists"/*.txt; do [ -f "$_file" ] && _files=$((_files+1)); done
  fi
  echo "  规则文件数 = $_files（文件名已隐藏）"
  echo
  echo "【白名单/黑名单】（域名已打码，只看条数是否合理）"
  echo "  白名单 = $(_count "$DATA/whitelist.txt" '^[[:space:]]*[^#[:space:]]') 条"
  echo "  手动放行 = $(_count "$DATA/whitelist.manual.txt" '.') 条"
  echo "  黑名单 = $(_count "$DATA/blacklist.txt" '^[[:space:]]*[^#[:space:]]') 条"
  echo "  自定义源 = $(_count "$DATA/sources.conf" '^custom_') 个"
  echo
  echo "【后台进程】"
  for n in guard fgwatch learn stats observe; do
    p=
    if [ -f "$DATA/$n.pid" ] && [ ! -L "$DATA/$n.pid" ]; then
      IFS= read -r p < "$DATA/$n.pid" 2>/dev/null || p=
    fi
    case "$p" in
      ''|*[!0-9]*|??????????*) echo "  $n = 未知（进程记录缺失或无效）" ;;
      *) if [ ! -r "/proc/$p/cmdline" ]; then
           echo "  $n = 未确认（进程记录不可读取）"
         else
           grep -qa "/$n.sh" "/proc/$p/cmdline" 2>/dev/null; _prc=$?
           case "$_prc" in
             0) echo "  $n = 进程匹配 (pid $p；仅为瞬时观察)" ;;
             1) echo "  $n = 未确认（进程与记录不匹配）" ;;
             *) echo "  $n = 未知（读取失败）" ;;
           esac
         fi ;;
    esac
  done
  echo
  # 只读扫描：进程记录被清掉时仍可判断旧 worker 是否还在（只报可发现/未发现）。
  echo "  进程记录缺失时的只读可见性 guards = $(_daemon_scan guard.sh)"
  echo "  进程记录缺失时的只读可见性 watcher = $(_daemon_scan fgwatch.sh)"
  echo "  进程记录缺失时的只读可见性 stats = $(_daemon_scan stats.sh)"
  echo
  echo "【历史占用】（判断是否规则过多）"
  echo "  hosts.full = $(_sz "$DATA/hosts.full")KB"
  echo "  lists 合计 = $(du -sk "$DATA/lists" 2>/dev/null | cut -f1)KB（空值为未知）"
  echo
  echo "【系统广告/组件状态】"
  echo "  未采集详细组件状态，以免包含应用信息。"
  echo "  系统修改登记条数 = $(_count "$DATA/system_applied.txt" '.')（不代表当前系统状态）"
  echo "  XSOF 登记格式统计 = $(_xsof_records)（不代表组件当前状态）"
echo
echo "【后台自动更新日志】（不包含页面更新）"
 if [ -f "$DATA/update.log" ] && [ ! -L "$DATA/update.log" ] && [ -r "$DATA/update.log" ]; then
  echo "  日志时间 = $(date -r "$DATA/update.log" '+%F %T' 2>/dev/null || echo 未知)"
  echo "  失败标记行数 = $(_count "$DATA/update.log" '✗')（最近日志，非历史总数）"
 else
  echo "  更新日志状态 = 未知（缺失或不可读取）"
 fi
 echo "【页面更新日志】（只输出固定状态，不输出日志原文）"
 _ui_latest=; _ui_time=0; _ui_seen=0; _ui_bad=0; _ui_tie=0
 for _ui_file in "$DATA"/update-ui-*.log; do
   [ -e "$_ui_file" ] || [ -L "$_ui_file" ] || continue
   _ui_seen=$((_ui_seen+1))
   if [ "$_ui_seen" -gt 256 ] || [ -L "$_ui_file" ] || [ ! -f "$_ui_file" ] || [ ! -r "$_ui_file" ]; then _ui_bad=1; break; fi
   _ui_mtime=$(stat -c %Y "$_ui_file" 2>/dev/null) || _ui_mtime=
   case "$_ui_mtime" in ''|*[!0-9]*|?????????????*) _ui_bad=1; break ;; esac
   if [ -z "$_ui_latest" ] || [ "$_ui_mtime" -gt "$_ui_time" ]; then
     _ui_latest=$_ui_file; _ui_time=$_ui_mtime; _ui_tie=0
   elif [ "$_ui_mtime" -eq "$_ui_time" ]; then _ui_tie=1; fi
 done
 if [ "$_ui_bad" = 0 ] && [ "$_ui_tie" = 0 ] && [ -n "$_ui_latest" ] && size_ok_ui=$(stat -c %s "$_ui_latest" 2>/dev/null); then
   case "$size_ok_ui" in ''|*[!0-9]*|?????????*) _ui_bad=1 ;; *) [ "$size_ok_ui" -le 8388608 ] || _ui_bad=1 ;; esac
 else _ui_bad=1; fi
 if [ "$_ui_bad" = 0 ]; then
   _ui_summary=$(awk '
     /^UPDATE_EXIT=[0-9]+[[:space:]]*$/ {split($0,a,"="); gsub(/[[:space:]]/,"",a[2]); if(length(a[2])<=3 && a[2]+0<=255) code=a[2]}
     /^DONE[[:space:]]*$/ {done=1}
     /mount-failed|挂载归属未知|未修改挂载/ {mount=1}
     /下载失败|下载超时/ {download=1}
     END {printf "退出码=%s 完成标记=%s 挂载失败标记=%s 下载失败标记=%s",(code==""?"未知":code),(done?"有":"无"),(mount?"有":"无"),(download?"有":"无")}
   ' "$_ui_latest" 2>/dev/null) || _ui_summary=未知
   echo "  最近页面更新日志时间戳 = $_ui_time"
   echo "  $_ui_summary（仅采样，不代表实际挂载或联网成功）"
 else
   echo "  未知（无日志、不可读取、过大、日志过多或时间相同）"
 fi
 echo "【规则生成诊断】"
 echo "  规则版本 = $(_buildrev_summary)"
 echo "  重建锁 = $(_presence "$DATA/build.lock")"
 echo "  白名单事务 = $(_presence "$DATA/.whitelist.pending")"
 echo "  hosts.full 权限|硬链接 = $(stat -c '%a|%h' "$DATA/hosts.full" 2>/dev/null || echo 未知)"
 echo "  build.rev 权限|硬链接 = $(stat -c '%a|%h' "$DATA/build.rev" 2>/dev/null || echo 未知)"
 echo "  后台重建失败类别 = $(_failure_category "$DATA/rebuild.log")"
 if [ "$_ui_bad" = 0 ] && [ -n "$_ui_latest" ]; then
   echo "  最近页面更新失败类别 = $(_failure_category "$_ui_latest")"
 else
   echo "  最近页面更新失败类别 = 未知（无日志、不可读取、过大、日志过多或时间相同）"
 fi
 echo "  （失败类别仅按已知标记归类，不输出日志原文）"
 echo "【界面操作记录】"
 _ui_diagnostic
 echo "【有限历史与缓存摘要】"
  echo "  后台启动提交失败次数|末次时间 = $(_guard_summary start)"
  echo "  规则自愈提交失败次数|末次时间 = $(_guard_summary heal)"
   echo "  规则自愈状态未知次数|末次时间 = $(_guard_summary heal_unknown)"
   echo "  本次启动自动重建预约 = $(_boot_marker_presence auto)（仅代表尝试，不证明启动）"
   echo "  本次启动旧自愈预约 = $(_boot_marker_presence old)（仅代表尝试，不证明启动）"
   echo "  历史自愈标记 = $(_presence "$DATA/.autoheal.tried")（未知对象保留）"
   echo "  历史待重建标记 = $(_presence "$DATA/rebuild.pending")（保留不等于仍需重建）"
   echo "  本次启动重建入口 已准备|已观察|未确认 = $(_rebuild_entry_summary)（只覆盖部分后台重建，不代表完成或当前运行）"
 echo "  后台重建挂载失败标记行数 = $(_count "$DATA/rebuild.log" 'mount-failed|mount failed|failed [(]mount[)]')"
 echo "  后台重建执行失败标记行数 = $(_count "$DATA/rebuild.log" 'rebuild: failed|failed [(]rebuild[)]')"
 echo "  仅为现存日志片段；不输出日志原文，不能证明其他环节正常。"
 echo "  开屏已登记锁定条数 = $(_count "$DATA/splash_locked.list" '.')（不代表当前仍锁定）"
 echo "  开屏跳过登记条数 = $(_count "$DATA/splash_skip.txt" '.')"
 if [ -d "$DATA/cache" ] && [ -r "$DATA/cache" ] && [ -x "$DATA/cache" ]; then
   _cache_n=0; for _f in "$DATA"/cache/*.sig; do [ -f "$_f" ] && _cache_n=$((_cache_n+1)); done
   echo "  解析缓存签名文件数 = $_cache_n（不代表有效或命中）"
 else echo "  解析缓存签名文件数 = 未知"; fi
echo
echo "【能力探测】"
# 关键能力探测：很多「功能不生效」最后都归到这几条
echo "  nsenter  = $(command -v nsenter >/dev/null 2>&1 && echo 有 || echo 无)"
echo "  uiautomator = $(command -v uiautomator >/dev/null 2>&1 && echo 有 || echo 无)"
echo "  chattr   = 未探测（反馈不执行写入探测）"
echo "  SELinux  = $(getenforce 2>/dev/null || echo 未知)"
echo "  Root     = $(id -u 2>/dev/null)"
echo "  系统 hosts inode = $(stat -c '%i %s' /system/etc/hosts 2>/dev/null)"
echo "  源文件 inode     = $(stat -c '%i %s' "$DATA/hosts.full" 2>/dev/null)"
echo
echo "日志和自检原文未包含：可能含自定义链接或其他敏感内容。"
  echo
  echo "=================== 报告结束 ==================="
} 2>&1) || exit 1
printf '%s\n' "$_report" >&3 || exit 1
exec 3>&-

echo "$OUT"
_report_bytes=$(printf '%s\n' "$_report" | wc -c) || _report_bytes=
case "$_report_bytes" in *[!0-9\ ]*|'') echo 'size=未知' ;; *) echo "size=$(((_report_bytes + 1023) / 1024))KB" ;; esac

# share：生成完直接用系统分享面板发出去（用户不用去文件管理器翻目录）
# 用 am 发 SEND 意图、把报告正文放进 EXTRA_TEXT：
# 直接传 file:// 在 Android 7+ 会被拦（FileProvider 限制），传文本最稳，8KB 完全放得下。
if [ "$SHARE" = 1 ]; then
    if command -v am >/dev/null 2>&1; then
      am start --user 0 -a android.intent.action.SEND -t text/plain \
        --es android.intent.extra.SUBJECT "净网去广告 反馈报告 $(date '+%m-%d %H:%M')" \
        --es android.intent.extra.TEXT "$_report" >/dev/null 2>&1 \
        && echo "share=ok" || echo "share=fail"
    else
      echo "share=no-am"
    fi
fi
)
