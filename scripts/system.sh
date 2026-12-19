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
has_rec() { grep -qxF "$1" "$ST" 2>/dev/null; }
drop_rec() { grep -vxF "$1" "$ST" > "$ST.n"; cat "$ST.n" > "$ST" && rm -f "$ST.n"; }
# 从记录里去掉一类条目（已经还原、不再由本模块管的那些）
unrec() { grep -v -E "$1" "$ST" > "$ST.n" 2>/dev/null; cat "$ST.n" > "$ST" 2>/dev/null; rm -f "$ST.n"; }

miui_off() {
  is_miui || { echo "status=skipped"; echo "非 MIUI / HyperOS，跳过"; return 0; }
  _ok=0; _fail=0
  for _item in passport_ad_status theme_show_ad; do
    case "$_item" in passport_ad_status) _key=passport_ad_status; _target=OFF ;; theme_show_ad) _key=com.android.thememanager.preferences.using_theme_show_ad; _target=false ;; esac
    if has_rec "miui:$_item"; then _fail=$((_fail+1)); echo "fail=$_item 旧记录原状态未知"; continue; fi
    _existing=$(grep -F "miui:$_item:" "$ST" 2>/dev/null)
    if [ -n "$_existing" ]; then
      case "$_existing" in "miui:$_item:absent"|"miui:$_item:ON"|"miui:$_item:OFF"|"miui:$_item:true"|"miui:$_item:false") : ;; *) _fail=$((_fail+1)); echo "fail=$_item 记录无效"; continue ;; esac
    else
      [ "${REAPPLY:-0}" = 1 ] && continue
      _list=$(settings list global 2>/dev/null) || { _fail=$((_fail+1)); echo "fail=$_item 无法读取原值"; continue; }
      _lines=$(printf '%s\n' "$_list" | grep -F "$_key=")
      case "$_lines" in '') _orig=absent ;; "$_key=ON") _orig=ON ;; "$_key=OFF") _orig=OFF ;; "$_key=true") _orig=true ;; "$_key=false") _orig=false ;; *) _fail=$((_fail+1)); echo "fail=$_item 原值无法安全解析"; continue ;; esac
      rec "miui:$_item:$_orig" || { _fail=$((_fail+1)); echo "fail=$_item 无法记录原值"; continue; }
    fi
    if settings put global "$_key" "$_target" >/dev/null 2>&1; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=$_item 设置失败，保留记录"; fi
  done
  _component=com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity
  if has_rec "pm:$_component"; then _fail=$((_fail+1)); echo "fail=主题组件旧记录原状态未知";
  else
    _existing=$(grep -F "pm:$_component:" "$ST" 2>/dev/null)
    if [ -n "$_existing" ]; then
      case "$_existing" in "pm:$_component:default"|"pm:$_component:enabled"|"pm:$_component:disabled") : ;; *) _fail=$((_fail+1)); echo "fail=主题组件记录无效"; _existing=invalid ;; esac
    elif [ "${REAPPLY:-0}" = 1 ]; then
      _existing=skip
    else
      _dump=$(dumpsys package com.android.thememanager 2>/dev/null) || _dump=
      if [ -z "$_dump" ] || ! printf '%s\n' "$_dump" | grep -q 'User 0:' || printf '%s\n' "$_dump" | grep -q 'User [1-9][0-9]*:'; then
        _fail=$((_fail+1)); echo "fail=无法安全确认主题组件状态"; _existing=invalid
      elif ! printf '%s\n' "$_dump" | grep -Fq "${_component#*/}"; then
        echo "skip=主题广告页面组件不存在"; _existing=skip
      else
        _state=0; _disabled=0; _section=; _user=0; _bad=0
        while IFS= read -r _line; do
          _trim=$(printf '%s\n' "$_line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
          case "$_trim" in 'User 0:'*) _user=1; _section= ;; 'User '[0-9]*:*) _user=0; _section= ;; esac
          [ "$_user" = 1 ] || continue
          case "$_trim" in enabledComponents:) _section=e; continue ;; disabledComponents:) _section=d; continue ;; *:) _section= ;; esac
          case "$_trim" in *"${_component#*/}"*)
            if [ "$_trim" != "${_component#*/}" ]; then _bad=1
            else case "$_section" in e) _state=$((_state+1)) ;; d) _disabled=$((_disabled+1)) ;; *) _bad=1 ;; esac; fi ;;
          esac
        done <<__MIUI_DUMP__
$_dump
__MIUI_DUMP__
        case "$_state:$_disabled:$_bad" in 0:0:0) _orig=default ;; 1:0:0) _orig=enabled ;; 0:1:0) _orig=disabled ;; *) _orig=invalid ;; esac
        if [ "$_orig" = invalid ]; then _fail=$((_fail+1)); echo "fail=主题组件状态冲突"; _existing=invalid
        elif rec "pm:$_component:$_orig"; then _existing="pm:$_component:$_orig";
        else _fail=$((_fail+1)); echo "fail=无法记录主题组件状态"; _existing=invalid; fi
      fi
    fi
    case "$_existing" in pm:*) if pm disable "$_component" >/dev/null 2>&1; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=主题组件禁用失败，保留记录"; fi ;; esac
  fi
  echo "miui_ok=$_ok"; echo "miui_fail=$_fail"
  [ "$_fail" = 0 ]
}

miui_on() {
  _ok=0; _fail=0
  for _item in passport_ad_status theme_show_ad; do
    case "$_item" in passport_ad_status) _key=passport_ad_status ;; theme_show_ad) _key=com.android.thememanager.preferences.using_theme_show_ad ;; esac
    if has_rec "miui:$_item"; then _fail=$((_fail+1)); echo "fail=$_item 旧记录原状态未知，保留记录"; continue; fi
    _record=$(grep -F "miui:$_item:" "$ST" 2>/dev/null)
    [ -n "$_record" ] || continue
    case "$_record" in
      "miui:$_item:absent") settings delete global "$_key" >/dev/null 2>&1 ;;
      "miui:$_item:ON"|"miui:$_item:OFF"|"miui:$_item:true"|"miui:$_item:false") settings put global "$_key" "${_record##*:}" >/dev/null 2>&1 ;;
      *) _fail=$((_fail+1)); echo "fail=$_item 记录无效"; continue ;;
    esac
    if [ $? = 0 ] && drop_rec "$_record"; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=$_item 恢复失败，保留记录"; fi
  done
  _component=com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity
  if has_rec "pm:$_component"; then _fail=$((_fail+1)); echo "fail=主题组件旧记录原状态未知，保留记录";
  else
    _record=$(grep -F "pm:$_component:" "$ST" 2>/dev/null)
    if [ -n "$_record" ]; then
      case "$_record" in "pm:$_component:default") _cmd=default-state ;; "pm:$_component:enabled") _cmd=enable ;; "pm:$_component:disabled") _cmd=disable ;; *) _cmd=invalid ;; esac
      if [ "$_cmd" != invalid ] && pm "$_cmd" "$_component" >/dev/null 2>&1 && drop_rec "$_record"; then _ok=$((_ok+1)); else _fail=$((_fail+1)); echo "fail=主题组件恢复失败或记录无效，保留记录"; fi
    fi
  fi
  echo "miui_ok=$_ok"; echo "miui_fail=$_fail"
  [ "$_fail" = 0 ]
}

analytics_off() {
  has_pkg com.miui.analytics || { echo "本机没有 com.miui.analytics"; return 0; }
  _ok=0; _fail=0
  if has_rec analytics:off; then
    echo "fail=统计组件旧记录原状态未知，未修改；请先处理旧记录"
    return 1
  fi
  _ad=$(dumpsys package com.miui.analytics 2>/dev/null)
  _ad_user=$(printf '%s\n' "$_ad" | grep 'User 0:')
  _ae=$(printf '%s\n' "$_ad_user" | sed -n 's/.*enabled=\([0-9]\).*/\1/p' | head -n 1)
  _as=$(printf '%s\n' "$_ad_user" | sed -n 's/.*suspended=\(true\|false\).*/\1/p' | head -n 1)
  if has_rec analytics:enable:0 && has_rec analytics:enable:1; then
    echo 'fail=统计组件原状态记录冲突，未修改'; return 1
  fi
  if [ "${REAPPLY:-0}" = 1 ]; then
    has_rec analytics:enable:0 && _ae=0
    has_rec analytics:enable:1 && _ae=1
    has_rec analytics:suspend && _as=false
  else
    # 用户再次操作或系统重置后，只复用最初的原状态，避免记录相互冲突。
    case "$_ae" in 0|1)
      if has_rec analytics:enable:0; then _ae=0
      elif has_rec analytics:enable:1; then _ae=1; fi ;;
    esac
  fi
  case "$_ae" in
    0|1) if [ "${REAPPLY:-0}" != 1 ] || has_rec "analytics:enable:$_ae"; then
      if ! rec "analytics:enable:$_ae"; then _fail=$((_fail+1)); echo "fail=无法记录统计组件原状态";
      elif pm disable-user --user 0 com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
      else _fail=$((_fail+1)); echo "fail=统计组件 disable-user，保留恢复记录"; fi
    fi ;;
    2|3|4) : ;;
    *) _fail=$((_fail+1)); echo "fail=无法确认统计组件原启用状态" ;;
  esac
  case "$_as" in
    false) if [ "${REAPPLY:-0}" != 1 ] || has_rec analytics:suspend; then
      if ! rec analytics:suspend; then _fail=$((_fail+1)); echo "fail=无法记录统计组件暂停状态";
      elif pm suspend com.miui.analytics >/dev/null 2>&1; then _ok=$((_ok+1));
      else _fail=$((_fail+1)); echo "fail=统计组件 suspend，保留恢复记录"; fi
    fi ;;
    true) : ;;
    *) _fail=$((_fail+1)); echo "fail=无法确认统计组件原暂停状态" ;;
  esac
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

# 只读取用户 0 的组件覆盖状态；无法确认输出格式时返回 unknown。
_comp_state() { # dumpsys 输出 组件类名
  [ -n "$1" ] || { echo unknown; return; }
  printf '%s\n' "$1" | awk -v target="$2" '
    { if (index($0,target)) found=1
      line=$0; sub(/^[[:space:]]*/,"",line); sub(/[[:space:]]*$/,"",line)
      if (line ~ /^User 0:/) {user=1; user0++; sec=""; next}
      if (line ~ /^User [0-9]+:/) {user=0; sec=""; next}
      if (!user) next
      if (line=="enabledComponents:") {sec="e"; next}
      if (line=="disabledComponents:") {sec="d"; next}
      if (line ~ /:$/) {sec=""; next}
      if (index(line,target)) {
        if (line!=target || sec=="" || seen!="") bad=1; else seen=sec
      }
    }
    END {if (!found) print "absent"; else if (user0!=1 || bad) print "unknown";
         else if (seen=="d") print "disabled"; else print "enabled"}'
}
_xsof_one() { _sec_dump; _comp_state "$_DP" "${1#*/}"; }
_xsof_original() {
  _xo_sec=; _xo_state=default
  while IFS= read -r _xo_line; do
    case "$_xo_line" in
      *enabledComponents:*) _xo_sec=e ;;
      *disabledComponents:*) _xo_sec=d ;;
      *:) _xo_sec= ;;
    esac
    case "$_xo_line" in *"${1#*/}"*)
      case "$_xo_sec" in e) _xo_state=enabled ;; d) _xo_state=disabled ;; esac ;;
    esac
  done <<__XEOF__
$_DP
__XEOF__
  echo "$_xo_state"
}

xsof_off() {
  has_pkg com.miui.securitycenter || { echo "本机没有 com.miui.securitycenter（需小米 HyperOS）"; XSOF_NO_PACKAGE=1; return 0; }
  _sec_dump
  if printf '%s\n' "$_DP" | grep -q 'User [1-9][0-9]*:'; then
    echo "fail=多用户组件原状态无法安全确认"
    XSOF_FAILED=1; XSOF_FAILED_LIST=多用户
    return 1
  fi
  _ok=0; _skip=0; _fail=0; _failed_list=
  for _c in $XSOF_COMPONENTS; do
    if ! _xsof_exists "$_c"; then _skip=$((_skip+1)); continue; fi
    if has_rec "xsof:$_c"; then
      _fail=$((_fail+1)); _failed_list="$_failed_list ${_c##*/}(旧记录原状态未知)"; continue
    fi
    if has_rec "xsof:default:$_c" && has_rec "xsof:enabled:$_c"; then
      _fail=$((_fail+1)); _failed_list="$_failed_list ${_c##*/}(原状态记录冲突)"; continue
    fi
    if [ "${REAPPLY:-0}" = 1 ]; then
      has_rec "xsof:default:$_c" && _orig=default || { has_rec "xsof:enabled:$_c" && _orig=enabled || {
        continue
      }; }
    else
      if has_rec "xsof:default:$_c"; then _orig=default
      elif has_rec "xsof:enabled:$_c"; then _orig=enabled
      else _orig=$(_xsof_original "$_c"); fi
      [ "$_orig" = disabled ] && { _skip=$((_skip+1)); continue; }
    fi
    if ! rec "xsof:$_orig:$_c"; then
      _fail=$((_fail+1)); _failed_list="$_failed_list ${_c##*/}(无法记录原状态)"; continue
    fi
    _n=0
    while [ "$_n" -lt 3 ]; do
      _out=$(pm disable "$_c" 2>&1)
      case "$_out" in
        *"new state: disabled"*) _ok=$((_ok+1)); break ;;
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
    if has_rec "xsof:$_c" || { has_rec "xsof:default:$_c" && has_rec "xsof:enabled:$_c"; }; then
      _fail=$((_fail+1)); echo "fail=旧记录未知或原状态冲突:${_c##*/}"; continue
    fi
    for _orig in default enabled; do
      _record="xsof:$_orig:$_c"
      has_rec "$_record" || continue
      case "$_orig" in default) _cmd=default-state ;; enabled) _cmd=enable ;; esac
      if pm "$_cmd" "$_c" >/dev/null 2>&1 && drop_rec "$_record"; then _ok=$((_ok+1));
      else _fail=$((_fail+1)); echo "fail=恢复:${_c##*/}"; fi
    done
  done
  echo "xsof_on_ok=$_ok"; echo "xsof_on_fail=$_fail"
  [ "$_fail" = 0 ]
}

xsof_purge() {
  # 清空本地行为库（截图/录屏/装机记录）。不可恢复，但本来就是要清的目标。
  if [ -f "$XSOF_DB" ]; then
    _sz=$(du -h "$XSOF_DB" 2>/dev/null | cut -f1)
    _purge_rc=0
    rm -f "$XSOF_DB" "$XSOF_DB-journal" "$XSOF_DB-wal" "$XSOF_DB-shm" 2>/dev/null || _purge_rc=1
    for _purge_path in "$XSOF_DB" "$XSOF_DB-journal" "$XSOF_DB-wal" "$XSOF_DB-shm"; do
      if [ -e "$_purge_path" ] || [ -L "$_purge_path" ]; then _purge_rc=1; fi
    done
    if [ "$_purge_rc" != 0 ]; then echo "fail=行为库清理失败或存在残留"; return 1; fi
    echo "已清空行为库（原 $_sz）"
  else
    for _purge_path in "$XSOF_DB" "$XSOF_DB-journal" "$XSOF_DB-wal" "$XSOF_DB-shm"; do
      if [ -e "$_purge_path" ] || [ -L "$_purge_path" ]; then
        echo "fail=主库不存在或不可确认，但仍有残留；请人工核查"
        return 1
      fi
    done
    echo "行为库不存在（可能已禁用未生成，或非小米机型）"
  fi
}

xsof_status() {
  _tot=0; _dis=0; _present=0; _unknown=0
  # 先在这里查一次：下面每个组件的状态是在子 shell 里算的，缓存要从这里带进去
  _sec_dump
  for _c in $XSOF_COMPONENTS; do
    _tot=$((_tot+1))
    _s=$(_xsof_one "$_c")
    [ "$_s" = absent ] && continue
    _present=$((_present+1))
    [ "$_s" = disabled ] && _dis=$((_dis+1))
    [ "$_s" = unknown ] && _unknown=$((_unknown+1))
  done
  echo xsof_total=$_tot
  echo xsof_present=$_present
  echo xsof_disabled=$_dis
  echo xsof_unknown=$_unknown
  if [ -f "$XSOF_DB" ]; then echo xsof_db=$(du -h "$XSOF_DB" 2>/dev/null | cut -f1); else echo xsof_db=无; fi
}

analytics_on() {
  if ! has_pkg com.miui.analytics; then
    echo "本机没有 com.miui.analytics"
    if grep -q '^analytics:' "$ST" 2>/dev/null; then echo "fail=统计组件记录尚未恢复"; return 1; fi
    return 0
  fi
  _ok=0; _fail=0
  if has_rec analytics:suspend; then
    if pm unsuspend com.miui.analytics >/dev/null 2>&1 && drop_rec analytics:suspend; then _ok=$((_ok+1));
    else _fail=$((_fail+1)); echo "fail=统计组件 unsuspend"; fi
  fi
  for _ae in 0 1; do
    has_rec "analytics:enable:$_ae" || continue
    case "$_ae" in 0) _cmd=default-state ;; 1) _cmd=enable ;; esac
    if pm "$_cmd" --user 0 com.miui.analytics >/dev/null 2>&1 && drop_rec "analytics:enable:$_ae"; then _ok=$((_ok+1));
    else _fail=$((_fail+1)); echo "fail=统计组件恢复启用状态"; fi
  done
  if has_rec analytics:off; then _fail=$((_fail+1)); echo "fail=统计组件旧记录原状态未知，保留记录"; fi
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
    miui_off; _miui_rc=$?
    analytics_off; _analytics_rc=$?
    [ "$_miui_rc" = 0 ] && [ "$_analytics_rc" = 0 ]
    ;;
  on)
    # 同理：只恢复系统广告开关和统计组件，XSOF 组件保持用户自己的选择（恢复走 xsof-on）
    miui_on; _miui_rc=$?
    analytics_on; _analytics_rc=$?
    [ "$_miui_rc" = 0 ] && [ "$_analytics_rc" = 0 ]
    ;;
  miui-off) miui_off ;;
  miui-on)  miui_on ;;
  analytics-off) analytics_off ;;
  xsof-off)
    # 界面的确认框写明「会禁用 5 个组件并清空本地行为库」。
    # 但有组件禁用失败时不清库：清掉记录也没用（组件还在跑还会重建），
    # 而且是不可逆的数据删除，等用户重试成功再说。
    XSOF_FAILED=0
    XSOF_NO_PACKAGE=0
    if xsof_off; then
      if [ "$XSOF_NO_PACKAGE" = 1 ]; then echo "skip_purge=1"; else xsof_purge; fi
    else
      echo "有组件禁用失败（${XSOF_FAILED_LIST# }），已跳过清空行为库"
      echo "skip_purge=1"
      false
    fi ;;
  xsof-on)   xsof_on ;;
  xsof-purge) xsof_purge ;;
  xsof-status) xsof_status ;;
  xsof-one)  _xsof_one "$2" ;;
  analytics-on)  analytics_on ;;
  reapply)
    # 开机重跑：只重跑用户已经开过的项，没开过的不碰
    _any=0; _reapply_fail=0
    # 必须用 -E：系统自带的 toybox grep 不认基本正则里的「\|」，不加 -E 这一行永远匹配不到，
    # 开机后系统广告开关就不会重跑（busybox grep 认这个写法，所以在带 busybox 的环境里测不出来）
    if grep -q -E '^miui:|^pm:com.android.thememanager' "$ST" 2>/dev/null; then REAPPLY=1 miui_off || _reapply_fail=1; _any=1; fi
    if grep -q '^analytics:' "$ST" 2>/dev/null; then REAPPLY=1 analytics_off || _reapply_fail=1; _any=1; fi
    if grep -q '^xsof:' "$ST" 2>/dev/null; then REAPPLY=1 xsof_off || _reapply_fail=1; _any=1; fi
    [ "$_any" = 0 ] && echo "nothing to reapply"
    [ "$_reapply_fail" = 0 ]
    ;;
  applied) cat "$ST" 2>/dev/null ;;
  *) echo "usage: system.sh status|off|on|reapply|miui-off|miui-on|analytics-off|analytics-on|xsof-off|xsof-on|xsof-purge|xsof-status|xsof-one <组件>|applied （off/on 只管系统广告与统计组件，XSOF 走 xsof-off/xsof-on）" ;;
esac
