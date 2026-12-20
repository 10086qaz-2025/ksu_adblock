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
  echo
  echo "【规则状态】"
  echo "  应有规则 = $(_count "$DATA/hosts.full" '^0[.]0[.]0[.]0')"
  echo "  生效规则 = $(_count /system/etc/hosts '^0[.]0[.]0[.]0')"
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
  echo
  echo "【开关与状态】"
  for f in disabled paused suspended auto_update enabled \
           pathlock.enable splash.enable firewall.enable observe.enable; do
    [ -f "$DATA/$f" ] && echo "  $f = 存在"
  done
  _until=$(cat "$DATA/suspend.until" 2>/dev/null) || _until=未知
  case "$_until" in ''|*[!0-9]*|????????????*) _until=未知 ;; esac
  echo "  暂停截止 = $_until"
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
  echo "【历史占用】（判断是否规则过多）"
  echo "  hosts.full = $(_sz "$DATA/hosts.full")KB"
  echo "  lists 合计 = $(du -sk "$DATA/lists" 2>/dev/null | cut -f1)KB（空值为未知）"
  echo
  echo "【系统广告/组件状态】"
 echo "  未采集详细组件状态，以免包含应用信息。"
 echo "  系统修改登记条数 = $(_count "$DATA/system_applied.txt" '.')（不代表当前系统状态）"
echo
echo "【最近一次更新的结果】"
 if [ -f "$DATA/update.log" ] && [ ! -L "$DATA/update.log" ] && [ -r "$DATA/update.log" ]; then
  echo "  日志时间 = $(date -r "$DATA/update.log" '+%F %T' 2>/dev/null || echo 未知)"
  echo "  失败标记行数 = $(_count "$DATA/update.log" '✗')（最近日志，非历史总数）"
 else
  echo "  更新日志状态 = 未知（缺失或不可读取）"
 fi
 echo "【有限历史与缓存摘要】"
 echo "  后台启动提交失败次数|末次时间 = $(_guard_summary start)"
  echo "  规则自愈提交失败次数|末次时间 = $(_guard_summary heal)"
  echo "  规则自愈状态未知次数|末次时间 = $(_guard_summary heal_unknown)"
 echo "  仅 guard.log 保留片段，时间无年份；不包含后台重建执行失败。"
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
