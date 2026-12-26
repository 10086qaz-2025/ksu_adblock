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

# All writers cooperate on a boot-scoped lock. Never guess whether a lock is
# stale: after an interrupted writer, a reboot selects a fresh namespace.
system_lock() {
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || { echo 'fail=状态目录不可信'; return 1; }
  # A writable or foreign-owned directory permits another process to replace
  # lock and ledger paths between validation and atomic rename.
  _data_real=$(readlink -f "$DATA" 2>/dev/null) || _data_real=
  [ "$_data_real" = "$DATA" ] || { echo 'fail=状态目录路径不可信'; return 1; }
  _data_owner=$(stat -c %u "$DATA" 2>/dev/null) || _data_owner=
  _our_owner=$(id -u 2>/dev/null) || _our_owner=
  [ -n "$_our_owner" ] && [ "$_data_owner" = "$_our_owner" ] || { echo 'fail=状态目录所有者不可信'; return 1; }
  _data_mode=$(stat -c %a "$DATA" 2>/dev/null) || _data_mode=
  case "$_data_mode" in
    *[!0-7]*|'') echo 'fail=无法确认状态目录权限'; return 1 ;;
    *[2367][0-7]|*[0-7][2367]) echo 'fail=状态目录可被其他用户写入'; return 1 ;;
  esac
  _boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || _boot=
  case "$_boot" in ''|*[!a-fA-F0-9-]*) echo 'fail=无法确认启动标识'; return 1 ;; esac
  _lock="$DATA/.system-lock-$_boot"
  _wait=0
  while ! (umask 077; mkdir "$_lock") 2>/dev/null; do
    [ -d "$_lock" ] && [ ! -L "$_lock" ] || { echo 'fail=锁状态未知'; return 1; }
    _wait=$((_wait+1))
    [ "$_wait" -lt 10 ] || { echo 'fail=锁被占用或遗留，请检查后重启'; return 1; }
    sleep 1
  done
  trap 'system_unlock' EXIT
  trap 'exit 1' HUP INT TERM
  # Check replacement semantics before any settings/pm action, using only files
  # created in the private lock directory. Unsupported mv must fail closed.
  (umask 077; set -C; printf x > "$_lock/probe-src" && printf y > "$_lock/probe-dst") || { echo 'fail=无法检查原子替换'; return 1; }
  mv -fT "$_lock/probe-src" "$_lock/probe-dst" 2>/dev/null &&
    [ ! -e "$_lock/probe-src" ] && [ "$(cat "$_lock/probe-dst" 2>/dev/null)" = x ] || { echo 'fail=不支持安全替换'; return 1; }
  rm "$_lock/probe-dst" || { echo 'fail=无法清理私有测试文件'; return 1; }
  mkdir "$_lock/probe-dir" && (umask 077; set -C; printf x > "$_lock/probe-src") || { echo 'fail=无法检查目录替换'; return 1; }
  if mv -fT "$_lock/probe-src" "$_lock/probe-dir" 2>/dev/null; then echo 'fail=替换命令不安全'; return 1; fi
  [ -f "$_lock/probe-src" ] && [ -d "$_lock/probe-dir" ] && rm "$_lock/probe-src" && rmdir "$_lock/probe-dir" || { echo 'fail=无法确认替换语义'; return 1; }
  if [ -L "$ST" ] || { [ -e "$ST" ] && [ ! -f "$ST" ]; }; then
    echo 'fail=状态文件不可信'; return 1
  fi
  if [ ! -e "$ST" ]; then
    (umask 077; set -C; : > "$_lock/state") && ln "$_lock/state" "$ST" && rm "$_lock/state" || { echo 'fail=无法安全创建状态文件'; return 1; }
  fi
  _state_meta=$(stat -c '%u:%h:%s:%a' "$ST" 2>/dev/null) || _state_meta=
  case "$_state_meta" in *:*:*:*) : ;; *) echo 'fail=无法确认状态文件'; return 1 ;; esac
  _state_owner=${_state_meta%%:*}; _state_rest=${_state_meta#*:}
  _state_links=${_state_rest%%:*}; _state_rest=${_state_rest#*:}
  _state_size=${_state_rest%%:*}; _state_mode=${_state_rest#*:}
  case "$_state_owner:$_state_links:$_state_size:$_state_mode" in *[!0-9:]*|:*|*:) echo 'fail=状态文件元数据无效'; return 1 ;; esac
  case "$_state_mode" in *[!0-7]*|''|*[2367][0-7]|*[0-7][2367]) echo 'fail=状态文件权限不可信'; return 1 ;; esac
  [ "$_state_owner" = "$_our_owner" ] && [ "$_state_links" = 1 ] && [ "$_state_size" -le 1048576 ] && cat "$ST" >/dev/null 2>&1 || { echo 'fail=状态文件不可信或无法读取'; return 1; }
  if [ "$_state_size" -gt 0 ]; then
    _nul_probe=$(printf 'a\000b' | LC_ALL=C tr -d '\000' | wc -c 2>/dev/null) || _nul_probe=
    set -- $_nul_probe
    [ "$#" = 1 ] && [ "$1" = 2 ] || { echo 'fail=无法验证状态记录格式'; return 1; }
    _without_nul=$(LC_ALL=C tr -d '\000' < "$ST" 2>/dev/null | wc -c 2>/dev/null) || _without_nul=
    set -- $_without_nul
    [ "$#" = 1 ] && [ "$1" = "$_state_size" ] || { echo 'fail=状态记录包含无效字节或读取不完整'; return 1; }
    _last_byte=$(tail -c 1 "$ST" 2>/dev/null | od -An -tu1 2>/dev/null) || _last_byte=
    set -- $_last_byte
    [ "$#" = 1 ] && [ "$1" = 10 ] || { echo 'fail=状态记录末尾不完整，已保留文件'; return 1; }
  fi
}
system_unlock() {
  # Only files created in our private lock directory are removed.
  rm -f "$_lock/state" "$_lock/probe-src" "$_lock/probe-dst" 2>/dev/null
  rmdir "$_lock/probe-dir" 2>/dev/null || :
  rmdir "$_lock" 2>/dev/null || :
}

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
rec() {
  grep -qxF "$1" "$ST" 2>/dev/null && return 0
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  (umask 077; cat "$ST" > "$_lock/state" && printf '%s\n' "$1" >> "$_lock/state") || return 1
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  mv -fT "$_lock/state" "$ST"
}
has_rec() { grep -qxF "$1" "$ST" 2>/dev/null; }
drop_rec() {
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  (umask 077; grep -vxF "$1" "$ST" > "$_lock/state"; _gr=$?; [ "$_gr" = 0 ] || [ "$_gr" = 1 ]) || return 1
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  mv -fT "$_lock/state" "$ST"
}
# 从记录里去掉一类条目（已经还原、不再由本模块管的那些）
unrec() {
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  (umask 077; grep -v -E "$1" "$ST" > "$_lock/state"; _gr=$?; [ "$_gr" = 0 ] || [ "$_gr" = 1 ]) || return 1
  [ -f "$ST" ] && [ ! -L "$ST" ] || return 1
  mv -fT "$_lock/state" "$ST"
}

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
_sec_dump() { [ "${_DPDONE:-0}" = 1 ] || { _DP=$(dumpsys package com.miui.securitycenter 2>/dev/null) || _DP=; _DPDONE=1; }; }

# 只读取目标包用户 0 的组件覆盖状态；无法确认输出格式时返回 unknown。
_comp_override() { # dumpsys 输出 组件类名 包名
  [ -n "$1" ] || { echo unknown; return; }
  awk -v target="$2" -v pkg="$3" '
    {
      raw=$0; line=raw; sub(/^[[:space:]]*/,"",line)
      indent=length(raw)-length(line); sub(/[[:space:]]*$/, "", line)
      if (index(line,target)) found=1
      if (raw ~ /^[^[:space:]]/ && line ~ /:$/) {
        if (inpackages) {inpackages=0; complete=1; inpackage=0; user=0}
        if (line=="Packages:") {packages++; inpackages=1; complete=0}
        next
      }
      if (!inpackages) next
      if (raw ~ /^  Package \[/) {
        inpackage=(index(line,"Package [" pkg "]")==1 && substr(line,length("Package [" pkg "]")+1,1) ~ /[[:space:]]/)
        if (inpackage) packagecount++
        user=0; sec=""; next
      }
      if (!inpackage) next
      if (line ~ /^User [0-9]+:/) {
        user=(line ~ /^User 0:/); if (user) {
          user0++
          userindent=indent
          if (line !~ /(^|[[:space:]])installed=true([[:space:]]|$)/ || line !~ /(^|[[:space:]])enabled=[01]([[:space:]]|$)/) bad=1
        }
        sec=""; next
      }
      if (!user) next
      if (line!="" && indent<=userindent) {
        if (line=="enabledComponents:" || line=="disabledComponents:" || index(line,target)) bad=1
        user=0; sec=""; next
      }
      if (sec!="" && line!="" && indent<=secindent) sec=""
      if (line=="enabledComponents:") {if (++ec>1) bad=1; sec="e"; secindent=indent; next}
      if (line=="disabledComponents:") {if (++dc>1) bad=1; sec="d"; secindent=indent; next}
      if (line ~ /:$/) {sec=""; next}
      if (index(line,target)) {
        suffix=substr(line,length(target)+1)
        valid=(line==target || (sec=="d" && index(line,target)==1 && suffix ~ /^ \(lastDisabledCaller=[A-Za-z0-9_.]+\)$/))
        if (!valid || sec=="" || seen!="") bad=1; else seen=sec
      }
    }
    END {if (packages!=1 || !complete || packagecount!=1 || user0!=1 || bad) print "unknown";
         else if (!found) print "absent"; else if (seen=="d") print "disabled"; else if (seen=="e") print "enabled"; else print "default"}' <<__COMP_DUMP__
$1
__COMP_DUMP__
}
_comp_state() {
  _co_result=$(_comp_override "$1" "$2" "$3") || _co_result=unknown
  # 默认覆盖不等于组件在 manifest 中启用；UI 不猜测实际状态。
  [ "$_co_result" = default ] && _co_result=unknown
  echo "$_co_result"
}
_xsof_one() { _sec_dump; _comp_state "$_DP" "${1#*/}" com.miui.securitycenter; }
xsof_off() {
  has_pkg com.miui.securitycenter || { echo "未确认存在小米安全中心，已跳过小米 XSOF 组件；不能据此判断手机品牌"; XSOF_NO_PACKAGE=1; return 0; }
  _sec_dump
  _xo_users=$(awk '/User 0:/{zero=1} /User [1-9][0-9]*:/{other=1} END {if(other)print "multiple";else if(zero)print "single";else print "unknown"}' <<__XSOF_DUMP__
$_DP
__XSOF_DUMP__
  ) || _xo_users=unknown
  if [ "$_xo_users" != single ]; then
    echo "fail=多用户或查询结果不完整，组件原状态无法安全确认"
    XSOF_FAILED=1; XSOF_FAILED_LIST=多用户
    return 1
  fi
  # 先检查每个组件和全部已有记录，再进行任何修改。未知记录不可推测原状。
  _legacy=0
  while IFS= read -r _record || [ -n "$_record" ]; do
    case "$_record" in xsof:*)
      _known=0
      for _known_comp in $XSOF_COMPONENTS; do
        if [ "$_record" = "xsof:$_known_comp" ]; then _known=1; _legacy=$((_legacy+1)); break; fi
        if [ "$_record" = "xsof:default:$_known_comp" ] || [ "$_record" = "xsof:enabled:$_known_comp" ]; then _known=1; break; fi
      done
      if [ "$_known" != 1 ]; then echo 'fail=存在不明组件记录'; XSOF_FAILED=1; XSOF_FAILED_LIST=记录未知; return 1; fi ;;
    esac
  done < "$ST"
  set --
  for _c in $XSOF_COMPONENTS; do
    _xo_state=$(_comp_override "$_DP" "${_c#*/}" com.miui.securitycenter) || _xo_state=unknown
    case "$_xo_state" in disabled|enabled|absent) : ;; *)
      echo 'fail=组件查询不完整，拒绝修改或清理'; XSOF_FAILED=1; XSOF_FAILED_LIST=状态未知; return 1 ;;
    esac
    if has_rec "xsof:default:$_c" && has_rec "xsof:enabled:$_c"; then
      echo 'fail=组件原状态记录冲突'; XSOF_FAILED=1; XSOF_FAILED_LIST=记录冲突; return 1
    fi
    if has_rec "xsof:$_c"; then
      if has_rec "xsof:default:$_c" || has_rec "xsof:enabled:$_c" || [ "$_xo_state" != disabled ]; then
        echo 'fail=旧记录原状态或当前状态无法安全确认'; XSOF_FAILED=1; XSOF_FAILED_LIST=旧记录; return 1
      fi
    elif [ "$_xo_state" = absent ] && { has_rec "xsof:default:$_c" || has_rec "xsof:enabled:$_c"; }; then
      echo 'fail=已有记录的组件无法确认'; XSOF_FAILED=1; XSOF_FAILED_LIST=组件未知; return 1
    elif [ "$_xo_state" != disabled ] && { has_rec "xsof:default:$_c" || has_rec "xsof:enabled:$_c"; }; then
      echo 'fail=已有记录的组件状态发生变化，需人工核查'; XSOF_FAILED=1; XSOF_FAILED_LIST=状态变化; return 1
    fi
    set -- "$@" "$_xo_state"
  done
  [ "$#" -gt 0 ] || { echo 'fail=组件清单不可确认'; XSOF_FAILED=1; return 1; }
  if [ "$_legacy" -gt 0 ]; then
    echo "legacy_unknown=$_legacy"
    echo '已核查旧记录对应组件当前处于停用状态；原始状态未知，记录已保留，未修改其他组件。'
    XSOF_LEGACY=$_legacy; XSOF_FAILED=0; return 0
  fi
  _ok=0; _skip=0; _fail=0; _failed_list=
  for _c in $XSOF_COMPONENTS; do
    _xo_state=$1; shift
    case "$_xo_state" in absent|disabled) _skip=$((_skip+1)); continue ;; esac
    if [ "${REAPPLY:-0}" = 1 ]; then
      has_rec "xsof:default:$_c" && _orig=default || { has_rec "xsof:enabled:$_c" && _orig=enabled || {
        continue
      }; }
    else
      if has_rec "xsof:default:$_c"; then _orig=default
      elif has_rec "xsof:enabled:$_c"; then _orig=enabled
      else _orig=$_xo_state; fi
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
  echo "xsof: 禁用 $_ok 个，跳过 $_skip 个（不存在或已停用），失败 $_fail 个${_failed_list:+：$_failed_list}"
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
  off|on|miui-off|miui-on|analytics-off|analytics-on|xsof-off|xsof-on|xsof-purge|reapply|forget-legacy|uninstall-restore)
    system_lock || exit 1 ;;
esac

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
    _tc=$(_comp_state "$(dumpsys package com.android.thememanager 2>/dev/null)" "${THEME_AD#*/}" com.android.thememanager)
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
    # 旧格式（无原值）记录只能备份后重新记录，不能还原；标记出来供界面提供入口。
    if grep -q -E '^(miui:[A-Za-z0-9_]+|xsof:[A-Za-z0-9_./]+|analytics:off|pm:[^:]+)$' "$ST" 2>/dev/null; then
      echo old_record_format=1
    else
      echo old_record_format=0
    fi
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
    # 行为库是不可逆的用户数据，组件操作不再附带清理；单独入口需用户确认。
    XSOF_FAILED=0
    XSOF_LEGACY=0
    XSOF_NO_PACKAGE=0
    if xsof_off; then
      echo 'skip_purge=1'
      echo '未清空行为库；如需清理，请使用单独的清理入口并确认风险。'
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
  forget-legacy)
    # 旧版只记录“改过”，没有保存原值，无法还原也无法安全复用。
    # 唯一安全的处理是：原样备份旧记录，然后只把这些未知行从活动账本移走，
    # 新格式带原值的记录必须保留。绝不猜测旧原值，也不修改系统组件。
    _bk_dir=$DATA/system_applied.legacy-backup
    _bk=$_bk_dir/system_applied.$(date +%Y%m%d-%H%M%S).$$.txt
    [ -f "$ST" ] && [ ! -L "$ST" ] || { echo 'fail=状态记录不存在或不可信'; exit 1; }
    mkdir -p "$_bk_dir" && [ ! -L "$_bk_dir" ] || { echo 'fail=备份目录不可用'; exit 1; }
    (umask 077; set -C; cp -p "$ST" "$_bk") || { echo 'fail=旧记录备份失败，未改动'; exit 1; }
    cmp -s "$ST" "$_bk" || { echo 'fail=备份校验失败，未改动'; exit 1; }
    # 新格式带原值的行形如 miui:KEY:ORIG、xsof:ORIG:COMP、analytics:enable:N、
    # analytics:suspend、pm:COMP:ORIG，全部保留；旧格式（无原值）才移走。
    awk '
      function known_original(line) {
        if (line ~ /^miui:[A-Za-z0-9_]+:(absent|ON|OFF|true|false)$/) return 1
        if (line ~ /^xsof:(default|enabled):[A-Za-z0-9_.\/]+$/) return 1
        if (line == "analytics:suspend") return 1
        if (line ~ /^analytics:enable:[01]$/) return 1
        if (line ~ /^pm:[A-Za-z0-9_.]+\/[A-Za-z0-9_.]+:(default|enabled|disabled)$/) return 1
        return 0
      }
      { if (known_original($0)) print }' "$ST" > "$_lock/state" || {
      echo 'fail=无法整理旧记录，未改动'; exit 1; }
    mv -fT "$_lock/state" "$ST" || { echo 'fail=旧记录账本替换失败，备份保留'; exit 1; }
    echo "legacy_backup=$_bk"
    exit 0 ;;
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
  uninstall-restore)
    # 卸载恢复：精确还原有原值的记录；旧格式（无原值）只能回到系统默认值，
    # 并在输出和日志里写明“原值未知，按默认恢复”，不宣称还原用户原值。
    _fail=0
    if is_miui; then
      for _item in passport_ad_status theme_show_ad; do
        case "$_item" in
          passport_ad_status) _key=passport_ad_status ;;
          theme_show_ad) _key=com.android.thememanager.preferences.using_theme_show_ad ;;
        esac
        if has_rec "miui:$_item"; then
          # 旧格式无原值：删除本模块写过的键，让系统回到默认值；不猜测 ON/true。
          if settings delete global "$_key" >/dev/null 2>&1; then
            drop_rec "miui:$_item" || _fail=1
            echo "legacy_restored=$_item（原值未知，按默认恢复）"
          else _fail=1; fi
          continue
        fi
        _rec=$(grep -F "miui:$_item:" "$ST" 2>/dev/null)
        [ -n "$_rec" ] || continue
        case "$_rec" in
          "miui:$_item:absent") settings delete global "$_key" >/dev/null 2>&1 || _fail=1 ;;
          "miui:$_item:ON"|"miui:$_item:OFF"|"miui:$_item:true"|"miui:$_item:false")
            settings put global "$_key" "${_rec##*:}" >/dev/null 2>&1 || _fail=1 ;;
          *) _fail=1 ;;
        esac
        drop_rec "$_rec" || _fail=1
      done
      _component=com.android.thememanager/com.android.thememanager.ad.view.activity.AdWebViewActivity
      if has_rec "pm:$_component"; then
        pm default-state "$_component" >/dev/null 2>&1 || _fail=1
        drop_rec "pm:$_component" || _fail=1
        echo "legacy_restored=主题组件（原值未知，按默认恢复）"
      else
        _rec=$(grep -F "pm:$_component:" "$ST" 2>/dev/null)
        if [ -n "$_rec" ]; then
          case "$_rec" in
            "pm:$_component:default") pm default-state "$_component" >/dev/null 2>&1 || _fail=1 ;;
            "pm:$_component:enabled") pm enable "$_component" >/dev/null 2>&1 || _fail=1 ;;
            "pm:$_component:disabled") pm disable "$_component" >/dev/null 2>&1 || _fail=1 ;;
            *) _fail=1 ;;
          esac
          drop_rec "$_rec" || _fail=1
        fi
      fi
    fi
    if has_pkg com.miui.analytics; then
      if has_rec analytics:off; then
        pm enable --user 0 com.miui.analytics >/dev/null 2>&1 || _fail=1
        pm unsuspend com.miui.analytics >/dev/null 2>&1 || _fail=1
        drop_rec analytics:off || _fail=1
        echo "legacy_restored=统计组件（原值未知，按默认恢复）"
      fi
      if has_rec analytics:suspend; then
        pm unsuspend com.miui.analytics >/dev/null 2>&1 || _fail=1
        drop_rec analytics:suspend || _fail=1
      fi
      for _ae in 0 1; do
        has_rec "analytics:enable:$_ae" || continue
        case "$_ae" in 0) pm default-state --user 0 com.miui.analytics >/dev/null 2>&1 || _fail=1 ;;
                     1) pm enable --user 0 com.miui.analytics >/dev/null 2>&1 || _fail=1 ;;
        esac
        drop_rec "analytics:enable:$_ae" || _fail=1
      done
    fi
    for _c in $XSOF_COMPONENTS; do
      if has_rec "xsof:$_c"; then
        pm enable "$_c" >/dev/null 2>&1 || _fail=1
        drop_rec "xsof:$_c" || _fail=1
        echo "legacy_restored=${_c##*/}（原值未知，按启用恢复）"
        continue
      fi
      for _orig in default enabled; do
        _rec="xsof:$_orig:$_c"
        has_rec "$_rec" || continue
        case "$_orig" in default) pm default-state "$_c" >/dev/null 2>&1 || _fail=1 ;;
                      enabled) pm enable "$_c" >/dev/null 2>&1 || _fail=1 ;;
        esac
        drop_rec "$_rec" || _fail=1
      done
    done
    [ "$_fail" = 0 ] && echo restored || { echo 'fail:system-engine-restore'; exit 1; } ;;
  applied) cat "$ST" 2>/dev/null ;;
  *) echo "usage: system.sh status|off|on|reapply|miui-off|miui-on|analytics-off|analytics-on|xsof-off|xsof-on|xsof-purge|xsof-status|xsof-one <组件>|applied （off/on 只管系统广告与统计组件，XSOF 走 xsof-off/xsof-on）" ;;
esac
