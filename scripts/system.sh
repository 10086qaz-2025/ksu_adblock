#!/system/bin/sh
# 系统广告开关（移植自 ads 289 / GGAT_10007 的 mod/miui_ad.sh 与 mod/kill_Analysis.sh）
#   只做可撤销的 disable / suspend / settings 修改；
#   原模块里的 pm uninstall、pm clear（清空小米统计数据）没有移植。
#   所有改动记录在 $DATA/system_applied.txt，revert 可逐条还原。
# 两组功能互相独立，各走各的子命令：
#   系统广告开关 + 小米统计组件：off / on（reapply 按 miui: analytics: 记录重跑）
#   XSOF 涉诈检测组件：          xsof-off / xsof-on（reapply 按 xsof: 记录重跑）
# 只用系统自带的命令（pm / settings / dumpsys / grep / sed）：进应用页、自检都会跑 status，
# 不能指望 PATH 里有 busybox 的 awk（不同管理器不一样）
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
ST=$DATA/system_applied.txt
touch "$ST"

is_miui() { [ -n "$(getprop ro.miui.ui.version.name 2>/dev/null)" ] || [ -n "$(getprop ro.mi.product.model 2>/dev/null)" ]; }
# 包是否存在。注意：pm path 对「被 disable-user / suspend 的包」在部分 HyperOS 上会返回空，
# 只靠它判断会把本机确实装着的组件误报成「没有」，恢复按钮就变成空操作（用户反馈就是这么来的）。
# 这里三路探测，任一命中即算存在。
has_pkg() {
  pm path "$1" >/dev/null 2>&1 && return 0
  pm list packages -e "$1" 2>/dev/null | grep -qx "package:$1" && return 0
  pm list packages -d "$1" 2>/dev/null | grep -qx "package:$1" && return 0
  pm list packages -u -e "$1" 2>/dev/null | grep -qx "package:$1" && return 0
  dumpsys package "$1" 2>/dev/null | grep -qx "  Package \[$1\].*" && return 0
  return 1
}
# 记下「这一项是本模块改的」，开机重跑（reapply）时同一条不重复写：
# 以前每开一次机就多一行，记录文件越来越长
rec() { grep -qxF "$1" "$ST" 2>/dev/null || echo "$1" >> "$ST"; }
# 从记录里去掉一类条目（已经还原、不再由本模块管的那些）
unrec() { grep -v -E "$1" "$ST" > "$ST.n" 2>/dev/null; cat "$ST.n" > "$ST" 2>/dev/null; rm -f "$ST.n"; }

miui_off() {
  is_miui || { echo "status=skipped"; echo "非 MIUI / HyperOS，跳过"; return 0; }
  # 输出一律丢掉：settings put 成功时会回显旧值（null / 原值），会混进界面解析的 key=value 里
  _ok=0; _fail=0
  if settings put global passport_ad_status OFF >/dev/null 2>&1; then rec "miui:passport_ad_status"; _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=系统广告总开关"; fi
  if settings put global com.android.thememanager.preferences.using_theme_show_ad false >/dev/null 2>&1; then rec "miui:theme_show_ad"; _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=主题广告开关"; fi
  _out=$(pm disable com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity 2>&1); _rc=$?
  if [ "$_rc" = 0 ]; then rec "pm:com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity"; _ok=$((_ok+1));
  elif has_pkg com.android.thememanager; then _fail=$((_fail+1)); echo "fail=主题广告页面组件:${_out:-pm disable失败}";
  else echo "skip=主题广告页面组件不存在"; fi
  echo "miui_ok=$_ok"; echo "miui_fail=$_fail"
  [ "$_fail" = 0 ]
}

miui_on() {
  _ok=0; _fail=0
  if settings put global passport_ad_status ON >/dev/null 2>&1; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=系统广告总开关恢复"; fi
  if settings put global com.android.thememanager.preferences.using_theme_show_ad true >/dev/null 2>&1; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=主题广告开关恢复"; fi
  if has_pkg com.android.thememanager; then
    _out=$(pm enable com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity 2>&1); _rc=$?
    if [ "$_rc" = 0 ]; then _ok=$((_ok+1));
    else _fail=$((_fail+1)); echo "fail=主题广告页面组件恢复:${_out:-pm enable失败}"; fi
  else echo "skip=主题广告页面组件不存在"; fi
  if [ "$_fail" = 0 ]; then unrec '^miui:|^pm:com.android.thememanager'; fi
  echo "miui_ok=$_ok"; echo "miui_fail=$_fail"
  [ "$_fail" = 0 ]
}

analytics_off() {
  has_pkg com.miui.analytics || { echo "本机没有 com.miui.analytics"; return 0; }
  _ok=0; _fail=0
  if pm disable-user --user 0 com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
  else _fail=$((_fail+1)); echo "fail=统计组件 disable-user"; fi
  if pm suspend com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
  else _fail=$((_fail+1)); echo "fail=统计组件 suspend"; fi
  if [ "$_fail" = 0 ]; then rec "analytics:off"; fi
  echo "analytics_ok=$_ok"; echo "analytics_fail=$_fail"
  [ "$_fail" = 0 ]
}

# ===== XSOF 涉诈检测组件（集成自 XSOF Free v4.3.1，作者 dsh）=====
# 禁用小米 HyperOS 的 XSOF 行为采集组件，清空本地行为库。
# 组件名来自小米 15 / HyperOS 真机验证；其他机型不存在会静默跳过。
XSOF_COMPONENTS="
com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService
com.miui.securitycenter/com.xiaomi.security.xsof.MiSafetyDetectService
com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.provider.FraudDetectionProvider
com.miui.securitycenter/com.xiaomi.security.xsof.XSOFProvider
com.miui.securitycenter/com.miui.antifraud.AntiFraudReceiver
"
XSOF_DB=${ADB_XSOF_DB:-/data/misc/user/0/securitycenter/fraud_detection_data.db}

THEME_AD=com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity

# dumpsys package 手机管家一次要几百毫秒：同一次调用里只查一次，结果放在 _DP。
# （以前每个组件各查两三次，一次 status 要跑十几次，进应用页会卡两三秒）
_sec_dump() { [ "${_DPDONE:-0}" = 1 ] || { _DP=$(dumpsys package com.miui.securitycenter 2>/dev/null); _DPDONE=1; }; }
_xsof_exists() { _sec_dump; case "$_DP" in *"${1#*/}"*) return 0 ;; esac; return 1; }

# 组件在 dumpsys 输出里的状态：absent（本机没有）/ disabled / enabled。
# 只认 enabledComponents: 和 disabledComponents: 两段 —— 两段谁在前、有几个用户都不影响；
# 组件名出现在别处（解析表、内容提供者表）不算。两段里都没有 = 系统默认状态 = 启用
_comp_state() { # dumpsys 输出 组件类名
  case "$1" in *"$2"*) ;; *) echo absent; return 0 ;; esac
  _cs_sec=; _cs_seen=
  # 三点约束（都实测过，别改）：
  #  1) 不能用管道：while 会跑在子 shell，_cs_seen 赋值传不出来 → 永远返回 enabled
  #  2) heredoc 不能加引号（<<'EOF'）：那样 $1 完全不展开，函数直接失效
  #  3) 当前写法会展开一次 $1 的内容 —— dumpsys 文本里若含 $ / 反引号会被解释，
  #     但 Android dumpsys package 输出是纯 ASCII 组件名表，不含这些字符，实际安全
  while IFS= read -r _cs_l; do
    case "$_cs_l" in
      *enabledComponents:*) _cs_sec=e ;;
      *disabledComponents:*) _cs_sec=d ;;
      *:) _cs_sec= ;;                       # 别的小节标题：离开上面两段了
    esac
    case "$_cs_l" in *"$2"*) [ -n "$_cs_sec" ] && _cs_seen=$_cs_sec ;; esac
  done <<__XEOF__
$1
__XEOF__
  case "$_cs_seen" in d) echo disabled ;; *) echo enabled ;; esac
}
_xsof_one() { _sec_dump; _comp_state "$_DP" "${1#*/}"; }

xsof_off() {
  has_pkg com.miui.securitycenter || { echo "本机没有 com.miui.securitycenter（需小米 HyperOS）"; return 0; }
  _ok=0; _skip=0; _fail=0; _failed_list=
  for _c in $XSOF_COMPONENTS; do
    if ! _xsof_exists "$_c"; then _skip=$((_skip+1)); continue; fi
    _n=0
    while [ "$_n" -lt 3 ]; do
      _out=$(pm disable "$_c" 2>&1)
      case "$_out" in
        *"new state: disabled"*) _ok=$((_ok+1)); rec "xsof:$_c"; break ;;
      esac
      _n=$((_n+1)); sleep 2
    done
    if [ "$_n" -ge 3 ]; then
      _fail=$((_fail+1)); _failed_list="$_failed_list ${_c##*/}"
    fi
  done
  echo "xsof: 禁用 $_ok 个，跳过 $_skip 个（本机无此组件），失败 $_fail 个${_failed_list:+：$_failed_list}"
  # 供 xsof-off 分支判断：有失败就不清行为库（清了也白清，组件还在跑）
  XSOF_FAILED=$_fail
  XSOF_FAILED_LIST=$_failed_list
  [ "$_fail" = 0 ]
}

xsof_on() {
  _ok=0; _fail=0
  for _c in $XSOF_COMPONENTS; do
    if _xsof_exists "$_c"; then
      if pm enable "$_c" >/dev/null 2>&1; then _ok=$((_ok+1));
      else _fail=$((_fail+1)); echo "fail=恢复:${_c##*/}"; fi
    fi
  done
  # 无论是否有组件被恢复，都清除记录：组件本来就全启用时 unrec 也要执行，
  # 否则 reapply 时会重复执行 xsof_off（用户反馈「恢复后仍显示已禁用」）
  unrec '^xsof:'
  echo "xsof_on_ok=$_ok"; echo "xsof_on_fail=$_fail"
  [ "$_fail" = 0 ]
}

xsof_purge() {
  # 清空本地行为库（截图/录屏/装机记录）。不可恢复，但本来就是要清的目标。
  if [ -f "$XSOF_DB" ]; then
    _sz=$(du -h "$XSOF_DB" 2>/dev/null | cut -f1)
    rm -f "$XSOF_DB" "$XSOF_DB-journal" "$XSOF_DB-wal" "$XSOF_DB-shm" 2>/dev/null
    echo "已清空行为库（原 $_sz）"
  else
    echo "行为库不存在（可能已禁用未生成，或非小米机型）"
  fi
}

xsof_status() {
  _tot=0; _dis=0; _present=0
  # 先在这里查一次：下面每个组件的状态是在子 shell 里算的，缓存要从这里带进去
  _sec_dump
  for _c in $XSOF_COMPONENTS; do
    _tot=$((_tot+1))
    _s=$(_xsof_one "$_c")
    [ "$_s" = absent ] && continue
    _present=$((_present+1))
    [ "$_s" = disabled ] && _dis=$((_dis+1))
  done
  echo xsof_total=$_tot
  echo xsof_present=$_present
  echo xsof_disabled=$_dis
  if [ -f "$XSOF_DB" ]; then echo xsof_db=$(du -h "$XSOF_DB" 2>/dev/null | cut -f1); else echo xsof_db=无; fi
}

analytics_on() {
  if ! has_pkg com.miui.analytics; then
    echo "本机没有 com.miui.analytics"
    return 0
  fi
  _ok=0; _fail=0
  if pm unsuspend com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
  else _fail=$((_fail+1)); echo "fail=统计组件 unsuspend"; fi
  if pm enable --user 0 com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
  else _fail=$((_fail+1)); echo "fail=统计组件 enable"; fi
  if [ "$_fail" = 0 ]; then unrec '^analytics:'; fi
  echo "analytics_ok=$_ok"; echo "analytics_fail=$_fail"
  [ "$_fail" = 0 ]
}

case "$1" in
  status)
    if is_miui; then echo miui=1; else echo miui=0; fi
    echo miui_version=$(getprop ro.miui.ui.version.name 2>/dev/null || echo '-')
    # 两个开关的值只取一次，下面判「关没关」接着用
    _p=$(settings get global passport_ad_status 2>/dev/null); _p=${_p:-null}
    _t=$(settings get global com.android.thememanager.preferences.using_theme_show_ad 2>/dev/null); _t=${_t:-null}
    echo passport=$_p
    echo theme_ad=$_t
    # 系统广告这项关没关，看三个开关的实际值：系统广告总开关、主题广告开关、主题广告页面组件
    # （统计组件是单独一项，见下面的 analytics=）
    # 只统计「本机真的有这一项」的数量：
    # 以前固定按 3 项算，HyperOS 上主题广告页面组件可能不存在（或类名变了），
    # 就会永远显示 2/3，让用户以为没关干净（用户实机反馈就是这个）
    _sa=0; _sat=0
    _sat=$((_sat+1)); [ "$_p" = OFF ] && _sa=$((_sa+1))
    _sat=$((_sat+1)); [ "$_t" = false ] && _sa=$((_sa+1))
    # 传纯类名（去掉包名前缀），dumpsys 里只有类名；以前传全串导致永远匹配不到 → 误判「本机没有」
    _tc=$(_comp_state "$(dumpsys package com.android.thememanager 2>/dev/null)" "${THEME_AD#*/}")
    if [ "$_tc" != absent ]; then _sat=$((_sat+1)); [ "$_tc" = disabled ] && _sa=$((_sa+1)); fi
    # 统计组件也是这一组的一项：计入总数，UI 的 N/N 才和列出的项数对得上
    _ana=absent
    if has_pkg com.miui.analytics; then
      # enabled= 后面的数字：0 默认，1 已启用，2 已停用（pm disable），3 当前用户停用（pm disable-user）
      _e=$(dumpsys package com.miui.analytics 2>/dev/null | sed -n 's/.*enabled=\([0-9]\).*/\1/p' | head -n 1)
      _sat=$((_sat+1))
      case "$_e" in
        2|3) _sa=$((_sa+1)); _ana=disabled ;;
        0|1) _ana=enabled ;;
        *)   _ana=present ;;
      esac
    fi
    echo sysad_off=$_sa
    echo sysad_total=$_sat
    echo theme_ad_comp=$_tc
    echo analytics=$_ana
    _n=$(grep -c . "$ST" 2>/dev/null); echo applied=${_n:-0}
    xsof_status
    ;;
  off)
    # 只关系统广告开关和小米统计组件。XSOF 涉诈检测是另一项功能，只由 xsof-off 处理：
    # 以前这里连带禁用 XSOF 并清空行为库，「关闭系统广告」和 XSOF 两个开关绑在一起，
    # 只想去广告的用户也在不知情的情况下被关掉了反诈检测
    miui_off
    analytics_off
    ;;
  on)
    # 同理：只恢复系统广告开关和统计组件，XSOF 组件保持用户自己的选择（恢复走 xsof-on）
    miui_on
    analytics_on
    ;;
  miui-off) miui_off ;;
  miui-on)  miui_on ;;
  analytics-off) analytics_off ;;
  xsof-off)
    # 界面的确认框写明「会禁用 5 个组件并清空本地行为库」。
    # 但有组件禁用失败时不清库：清掉记录也没用（组件还在跑还会重建），
    # 而且是不可逆的数据删除，等用户重试成功再说。
    XSOF_FAILED=0
    if xsof_off; then
      xsof_purge
    else
      echo "有组件禁用失败（${XSOF_FAILED_LIST# }），已跳过清空行为库"
      echo "skip_purge=1"
    fi ;;
  xsof-on)   xsof_on ;;
  xsof-purge) xsof_purge ;;
  xsof-status) xsof_status ;;
  xsof-one)  _xsof_one "$2" ;;
  analytics-on)  analytics_on ;;
  reapply)
    # 开机重跑：只重跑用户已经开过的项，没开过的不碰
    _any=0
    # 必须用 -E：系统自带的 toybox grep 不认基本正则里的「\|」，不加 -E 这一行永远匹配不到，
    # 开机后系统广告开关就不会重跑（busybox grep 认这个写法，所以在带 busybox 的环境里测不出来）
    if grep -q -E '^miui:|^pm:com.android.thememanager' "$ST" 2>/dev/null; then miui_off; _any=1; fi
    if grep -q '^analytics:' "$ST" 2>/dev/null; then analytics_off; _any=1; fi
    if grep -q '^xsof:' "$ST" 2>/dev/null; then xsof_off; _any=1; fi
    [ "$_any" = 0 ] && echo "nothing to reapply"
    ;;
  applied) cat "$ST" 2>/dev/null ;;
  *) echo "usage: system.sh status|off|on|reapply|miui-off|miui-on|analytics-off|analytics-on|xsof-off|xsof-on|xsof-purge|xsof-status|xsof-one <组件>|applied （off/on 只管系统广告与统计组件，XSOF 走 xsof-off/xsof-on）" ;;
esac
