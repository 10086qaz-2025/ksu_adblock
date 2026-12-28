#!/system/bin/sh
# 一键自检：逐项检查可观察的配置与状态；不等同于实际拦截验证
# 用法：sh /data/adb/modules/ksu_adblock/scripts/verify.sh
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
ok=0; bad=0; warn=0
# busybox / awk 探测：脚本里要用 $AWK，必须先定义（之前漏了，随机抽样永远为空）
BB=
for _p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$_p" ] && BB=$_p && break
done
[ -z "$BB" ] && BB=$(command -v busybox 2>/dev/null)
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi
p() { printf '%s\n' "$*"; }
Y='✓'; N='✗'; W='⚠'

p "=========================================="
p " 去广告模块自检  $(date '+%F %T')"
p "=========================================="

# ---------- 0. 设备证据（一张截图就能定位「版本对不上/挂载是旧的」问题） ----------
p ""
p "【0】设备证据"
_ver=$(grep -m1 '^version=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)
p "  · 模块版本：${_ver:-未知}"
_live=$(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null); _live=${_live:-0}
p "  · 当前 hosts 中 0.0.0.0 规则：$_live 条"
_full=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _full=${_full:-0}
p "  · 应有规则：$_full 条（完整副本）"
_m=$(grep ' /system/etc/hosts ' /proc/mounts 2>/dev/null | head -1 | cut -c1-60)
_lowdetect=0; [ -f "$DATA/lowdetect" ] && [ ! -L "$DATA/lowdetect" ] && _lowdetect=1
if [ -n "$_m" ]; then
  p "  · hosts 挂载：$_m…"
else
  p "  · hosts 挂载：无（用的是系统原文件）"
fi
if [ "$_lowdetect" = 1 ]; then
  p "  · 当前为低检测模式：不挂载 hosts，域名拦截停用（路径锁定/开屏跳过/规则与名单保留）。"
elif [ "$_live" -lt 10 ] && [ "$_full" -ge 10 ]; then
  p "  $W 生效规则远少于应有规则 —— 规则没挂上（点「立即生效」或重启）"
  warn=$((warn+1))
fi
if [ -r /system/etc/hosts ] && [ -s "$DATA/hosts.full" ] && [ -r "$DATA/hosts.full" ]; then
  cmp -s /system/etc/hosts "$DATA/hosts.full" 2>/dev/null
  _cmp=$?
  if [ "$_cmp" = 0 ]; then
    p '  · 系统 hosts 与完整副本内容一致（不代表实际 DNS 拦截已验证）'
  elif [ "$_cmp" = 1 ]; then
    if [ "$_lowdetect" = 1 ] || [ -f "$DATA/disabled" ] || [ -f "$DATA/paused" ] || [ -f "$DATA/suspended" ]; then
      p '  · 系统 hosts 与完整副本不同；当前有关闭或暂停标记，可能属于预期状态，仍需核查。'
    else
      p "  $W 系统 hosts 与完整规则副本内容不一致，可能仍在使用旧规则；归属不明的挂载不会自动卸载，请查看修复结果或重启后重新自检。"
      warn=$((warn+1))
    fi
  else
    p "  $W 无法比较系统 hosts 与完整副本，请检查文件和比较工具。"
    warn=$((warn+1))
  fi
else
  p "  $W 系统 hosts 或完整副本不可读，无法比较内容。"
  warn=$((warn+1))
fi

# ---------- 1. hosts 挂载 ----------
p ""
p "【1】hosts 拦截"
if [ "$_lowdetect" = 1 ]; then
  p "  $Y 低检测模式已开启，不挂载 hosts（因此不产生 /system/etc/hosts 挂载痕迹）；域名拦截停用。"
  ok=$((ok+1))
elif [ -f /system/etc/hosts ] && [ -r /system/etc/hosts ]; then
  n=$_live
  mark=$(head -n1 /system/etc/hosts 2>/dev/null)
  # 判断「挂没挂上」看首行标记 + 规则数，不按 1000 条的硬阈值：
  # 首次安装只有基础规则（259 条）也是真的挂上了，报红叉会把新用户吓到
  if [ "$mark" = "# ksu_adblock" ] && [ "$n" -ge 10 ]; then
    p "  $Y 当前 hosts 带本模块标记，包含 $n 条规则（不证明实际拦截）"
    ok=$((ok+1))
    if [ "$n" -lt 1000 ]; then
      p "  $W 目前只有基础规则（$n 条）：要更全的拦截，点「下载最新规则」"
      warn=$((warn+1))
    fi
  elif [ "$mark" = "# ksu_adblock" ]; then
    p "  $W 当前 hosts 带本模块标记但规则为 $n 条 —— 自己关掉了「启用拦截」属正常，没关就点「重新生成」"
    warn=$((warn+1))
  elif [ "$n" -gt 1000 ]; then
    p "  $W 系统 hosts 里有 $n 条拦截规则，但首行不是本模块标记 —— 可能被其他模块接管（见【5】）"
    warn=$((warn+1))
  else
    p "  $N 系统 hosts 只有 $n 条规则 —— 规则没挂上，点「立即生效」或重启"
    bad=$((bad+1))
  fi
else
  p "  $N 读不到 /system/etc/hosts"
  bad=$((bad+1))
fi

# ---------- 2. hosts 规则内容抽样（不是解析或拦截测试） ----------
p ""
p "【2】hosts 规则内容抽样（非实际 DNS/广告拦截测试）"
if [ -f /system/etc/hosts ] && [ -r /system/etc/hosts ]; then
  _mark=$mark
  case "$_mark" in
    '# ksu_adblock') p "  · 当前文件带本模块标记；标记和内容不能证明解析器采用该文件。" ;;
    *) p "  $W 当前文件没有本模块标记，以下仅是文件内容，不代表本模块生效。"; warn=$((warn+1)) ;;
  esac
  # 一次读取 hosts，保留名单顺序、重复项及精确整行匹配；不创建共享临时文件。
  # awk 失败时回退逐项 grep，不能把检查失败误报为规则不存在。
  _force=/dev/null
  [ -r "$DATA/force_block.txt" ] && _force=$DATA/force_block.txt
  _hits=$($AWK -v force="$_force" '
    BEGIN {
      n=split("doubleclick.net googleads.g.doubleclick.net c2.gdt.qq.com fraud-detection.engine.miui.com eps.caict.ac.cn obus-dctech-cn.heytapmobi.com", a, " ")
      while ((rc = (getline line < force)) > 0)
        if (line ~ /^[a-z0-9.-]+\.[a-z0-9-]+$/) a[++n]=line
      if (rc < 0) exit 2
      close(force)
      a[++n]="api.installer.xiaomi.com"; a[++n]="app-installer-cn.heytapmobi.com"
      for (i=1; i<=n; i++) wanted["0.0.0.0 " a[i]]=1
    }
    $0 in wanted { found[$0]=1 }
    END { if (rc >= 0) for (i=1; i<=n; i++) print (found["0.0.0.0 " a[i]] ? "1 " : "0 ") a[i] }
  ' /system/etc/hosts 2>/dev/null) && _batch=1 || _batch=0
  _has_rule() {
    if [ "$_batch" = 1 ]; then
      case "
$_hits
" in *"
1 $1
"*) return 0 ;; *) return 1 ;; esac
    fi
    grep -qxF "0.0.0.0 $1" /system/etc/hosts 2>/dev/null
  }
  for d in doubleclick.net googleads.g.doubleclick.net c2.gdt.qq.com fraud-detection.engine.miui.com eps.caict.ac.cn obus-dctech-cn.heytapmobi.com; do
    if _has_rule "$d"; then
      p "  · 规则存在：$d"
    else
      p "  · 未找到精确规则：$d"
    fi
  done
  if [ -s "$DATA/force_block.txt" ]; then
    p "  · 强制名单仅作内容核对，白名单及规则生成结果可能影响实际内容："
    for d in $(grep -E '^[a-z0-9.-]+\.[a-z0-9-]+$' "$DATA/force_block.txt" 2>/dev/null); do
      if _has_rule "$d"; then
        p "    规则存在：$d"
      else
        p "    未找到精确规则：$d"
      fi
    done
  fi
  for d in api.installer.xiaomi.com app-installer-cn.heytapmobi.com; do
    if _has_rule "$d"; then
      p "  $W 当前文件含安装校验域名规则：$d；可能影响安装，请检查配置。"
      warn=$((warn+1))
    else
      p "  · 当前文件未找到安装校验域名精确规则：$d（不保证实际解析或安装）"
    fi
  done
else
  p "  $W 当前 hosts 不可读，无法抽样；不能判断拦截是否生效。"
  warn=$((warn+1))
fi
p "  · 未进行 DNS 解析、网络请求或广告展示实测。"

# ---------- 3. chattr 能力 ----------
p ""
p "【3】chattr 不可变能力（决定开屏/路径锁定是否有效）"
_td=$(umask 077; mktemp -d "$DATA/.verify_chattr.XXXXXX" 2>/dev/null)
case "$_td" in "$DATA"/.verify_chattr.*) ;; *) _td= ;; esac
T=$_td/probe
if [ -z "$_td" ] || [ ! -d "$_td" ] || [ -L "$_td" ] || ! (set -C; : > "$T") 2>/dev/null; then
  p "  $W 无法创建私有探针，未检查 chattr；如有临时目录则保留"
  warn=$((warn+1))
elif chattr +i "$T" 2>/dev/null; then
  if chattr -i "$T" 2>/dev/null; then
    p "  $Y 临时探针 chattr +i/-i 命令成功（不保证其他路径可锁定）"
    ok=$((ok+1))
    if ! rm "$T" 2>/dev/null || ! rmdir "$_td" 2>/dev/null; then
      p "  $W 探针清理失败，保留剩余内容供人工核查：$_td"
      warn=$((warn+1))
    fi
  else
    p "  $W 探针解除不可变标志失败，保留探针及目录供人工核查：$_td"
    warn=$((warn+1))
  fi
else
  p "  $W chattr +i 返回失败，探针状态不确定，保留探针及目录供人工核查：$_td"
  warn=$((warn+1))
fi

# ---------- 4. 新版规则与旧版记录分别核查 ----------
p ""
p "【4】iptables 组件拦截"
_fw_status=$(sh "$MODDIR/scripts/firewall_managed.sh" status 2>/dev/null) || _fw_status=
_fw_desired=$(printf '%s\n' "$_fw_status" | $AWK -F= '$1=="desired" {print $2}')
_fw4=$(printf '%s\n' "$_fw_status" | $AWK -F= '$1=="ipv4" {print $2}')
_fw6=$(printf '%s\n' "$_fw_status" | $AWK -F= '$1=="ipv6" {print $2}')
case "$_fw_desired:$_fw4:$_fw6" in
  on:on:on) p "  $Y 新版 IPv4／IPv6 规则均已读回（未验证实际出站流量）。"; ok=$((ok+1)) ;;
  off:off:off|removed:off:off) p "  · 未发现已登记的新版 IPv4／IPv6 拦截规则。" ;;
  off:unregistered:unregistered|removed:unregistered:unregistered) p "  · 新版防火墙尚未登记。" ;;
  *) p "  $W 新版防火墙启停或双栈状态未确认，请查看应用页。"; warn=$((warn+1)) ;;
esac
if [ -e "$DATA/firewall.enable" ] || [ -L "$DATA/firewall.enable" ] ||
   [ -e "$DATA/firewall_bak" ] || [ -L "$DATA/firewall_bak" ]; then
  p "  $W 有旧版启用标记或备份；新版未认领或清理旧规则，不能据此判断旧规则仍在。"
  warn=$((warn+1))
fi

# ---------- 5. 其他模块冲突 ----------
p ""
p "【5】与其他去广告模块的冲突"
conf=$(sh "$MODDIR/scripts/adblock.sh" conflicts 2>/dev/null) || conf=
case "$conf" in
  conflict=1*)
    p "  $N 发现其他模块也在改 hosts："
    printf '%s\n' "$conf" | tail -n +2 | while IFS= read -r _l; do
      case "$_l" in
        live=*)
          printf '     · 挂载线索：%s（不单独证明归属）\n' "${_l#live=}" ;;
        mod=*)
          _r=${_l#mod=}
          IFS='|' read -r _id _nm _n <<__R
$_r
__R
          case "$_n" in
            name) printf '     · %s（模块疑似去广告，未找到规则文件）\n' "${_nm:-$_id}" ;;
            *)    printf '     · %s（%s 条规则）\n' "${_nm:-$_id}" "$_n" ;;
          esac ;;
      esac
    done
    p "     可能发生覆盖，请核查共存情况"
    bad=$((bad+1)) ;;
  conflict=0)
    p "  · 未识别到已知 hosts 冲突，不排除其他冲突。" ;;
  *)
    p "  $W 冲突检查失败或结果未知，无法判断是否存在冲突。"
    warn=$((warn+1)) ;;
esac

# ---------- 6. 开屏/路径锁定实况 ----------
p ""
p "【6】锁定实况"
_ss=$(sh "$MODDIR/scripts/splash.sh" status 2>/dev/null) || _ss=
_ps=$(sh "$MODDIR/scripts/pathlock.sh" status 2>/dev/null) || _ps=
sl=$(printf '%s\n' "$_ss" | grep '^locked=' | cut -d= -f2)
pl=$(printf '%s\n' "$_ps" | grep '^locked=' | cut -d= -f2)
case "$sl" in ''|*[!0-9]*) sl=unknown ;; esac
case "$pl" in ''|*[!0-9]*) pl=unknown ;; esac
p "  · 开屏缓存锁定登记数：$sl"
p "  · 路径锁定登记数：$pl"
_sp_on=0; [ -f "$DATA/splash.enable" ] && _sp_on=1; [ -s "$DATA/splash_locked.list" ] && _sp_on=1
_pl_on=0; [ -f "$DATA/pathlock.enable" ] && _pl_on=1
if [ "$sl" = unknown ] || [ "$pl" = unknown ]; then
  p "  $W 一项或多项锁定状态未知，不能判断锁定是否生效。"
  warn=$((warn+1))
elif [ "$sl" -gt 0 ] || [ "$pl" -gt 0 ]; then
  # 抽查一个真的锁上没
  sample=$(cat "$DATA/splash_locked.list" 2>/dev/null | head -1 | awk '{print $1" "$2}')
  if [ -n "$sample" ]; then
    set -- $sample
    pkg=$1; rel=$2
    case "$rel" in
      @sdcard:*) t=/data/media/0/Android/data/$pkg/${rel#@sdcard:} ;;
      *) t=/data/data/$pkg/$rel ;;
    esac
    if [ -e "$t" ]; then
      la=$(lsattr -d "$t" 2>/dev/null)
      case "${la%% *}" in
        *i*) p "  $Y 抽查 $pkg/$rel：确实带 i 标志" ;;
        *)   p "  $W 抽查 $pkg/$rel：存在但没 i 标志（可能是弱锁定）" ;;
      esac
    else
      p "  $W 抽查 $pkg/$rel：目录不存在（App 未安装或已清理）"
    fi
  fi
  p "  $W 登记数量和抽样不能证明全部锁定生效或归属。"
  warn=$((warn+1))
elif [ "$_sp_on" = 1 ] || [ "$_pl_on" = 1 ]; then
  p "  $W 已设置开启，但没有登记；请先核查路径和锁定风险。"
  warn=$((warn+1))
else
  p "  · 锁定功能未开启（开屏缓存锁定 / 路径锁定都是可选功能，需要时在「应用」页打开）"
fi

# ---------- 7. 统计与守护 ----------
p ""
p "【7】运行状态"
st=$(sh "$MODDIR/scripts/stats.sh" status 2>/dev/null) || st=
case "$(printf '%s\n' "$st" | grep '^ipt=' | head -1)" in
  ipt=1) p "  · iptables 只读查询成功；未验证统计规则或命中计数。" ;;
  ipt=0) p "  $W iptables 只读查询未成功；统计状态未知。"; warn=$((warn+1)) ;;
  *) p "  $W 统计状态查询失败或结果未知。"; warn=$((warn+1)) ;;
esac
# 回滚备份是否可用（更新失败时可一键恢复）
if [ -s "$DATA/hosts.prev" ]; then
  p "  $Y 规则回滚备份可用（$(cat $DATA/hosts.prev.time 2>/dev/null || echo '上次更新前')）"
  ok=$((ok+1))
else
  p "  $W 暂无回滚备份（成功更新一次规则后自动生成）"
  warn=$((warn+1))
fi

# ---------- 8. 系统广告开关 / XSOF 组件（两项互相独立，分开检查） ----------
p ""
p "【8】系统广告开关与隐私组件"
if [ -f "$MODDIR/scripts/system.sh" ]; then
  _sy=$(sh "$MODDIR/scripts/system.sh" status 2>/dev/null) || _sy=
  _syk() { printf '%s\n' "$_sy" | sed -n "s/^$1=//p" | head -n 1; }
  _miui=$(_syk miui); _saoff=$(_syk sysad_off); _ana=$(_syk analytics); _sat=$(_syk sysad_total)
  _xp=$(_syk xsof_present); _xd=$(_syk xsof_disabled); _xu=$(_syk xsof_unknown)
  _sys_valid=1; _xsof_valid=1
  case "$_saoff" in ''|*[!0-9]*) _sys_valid=0 ;; esac
  case "$_sat" in ''|*[!0-9]*|0) _sys_valid=0 ;; esac
  for _v in "$_xp" "$_xd" "$_xu"; do case "$_v" in ''|*[!0-9]*) _xsof_valid=0 ;; esac; done
  if [ "$_sys_valid" = 1 ] && { [ "$_sat" -eq 0 ] || [ "$_saoff" -gt "$_sat" ]; }; then _sys_valid=0; fi
  if [ "$_xsof_valid" = 1 ] && ! awk -v d="$_xd" -v u="$_xu" -v p="$_xp" 'BEGIN{exit !(d+u<=p)}'; then _xsof_valid=0; fi
  if [ "$_miui" = "0" ]; then
    p "  $W 未检测到 MIUI 属性；系统广告状态及适用性未知。"
    warn=$((warn+1))
  elif [ "$_miui" != "1" ] || [ "$_sys_valid" = 0 ]; then
    p "  $W 系统广告状态未知，无法确认是否关闭。"
    warn=$((warn+1))
  elif [ "$_saoff" -ge "$_sat" ]; then
    p "  $Y 已计入的系统广告及统计项目均显示关闭或停用（$_saoff/$_sat；不代表未计入项目的状态）"
    ok=$((ok+1))
  elif [ "$_saoff" -eq 0 ]; then
    p "  · 系统广告开关：未关闭（不需要就保持原样）"
  else
    p "  $W 系统广告及统计项目部分完成：$_saoff/$_sat 已显示关闭或停用，其余未确认关闭。"
    warn=$((warn+1))
  fi
  # 小米统计组件是单独一项（点「关闭系统广告」会一并停用）
  case "$_ana" in
    disabled) p "  $Y 小米统计组件已停用" ;;
    enabled)  p "  · 小米统计组件：未停用（点「关闭系统广告」会一并停用）" ;;
    absent)   p "  · 小米统计组件：本机没有" ;;
    *)        p "  $W 小米统计组件状态未知"; warn=$((warn+1)) ;;
  esac
  if [ "$_xsof_valid" = 0 ]; then
    p "  $W XSOF 组件状态未知，无法确认是否禁用。"
    warn=$((warn+1))
  elif [ "$_xu" -gt 0 ]; then
    p "  $W XSOF 组件有 $_xu 项状态未知，无法确认是否禁用。"
    warn=$((warn+1))
  elif [ "$_xp" -eq 0 ]; then
    # system.sh 的零计数不能区分未找到与 dumpsys 查询失败。
    _brand=$(getprop ro.product.brand 2>/dev/null) || _brand=
    _manufacturer=$(getprop ro.product.manufacturer 2>/dev/null) || _manufacturer=
    _hyper=$(getprop ro.mi.os.version.name 2>/dev/null) || _hyper=
    case "$(printf '%s %s' "$_brand" "$_manufacturer" | tr '[:upper:]' '[:lower:]')" in
      *xiaomi*|*redmi*|*poco*) _device='品牌属性显示小米系' ;;
      *) _device='品牌未确认' ;;
    esac
    [ -n "$_hyper" ] && _device="$_device，检测到 HyperOS 属性"
    _sec=$(dumpsys package com.miui.securitycenter 2>/dev/null) && _sec_ok=1 || _sec_ok=0
    if [ "$_sec_ok" = 1 ] && printf '%s\n' "$_sec" | grep -q 'Package \[com\.miui\.securitycenter\]' && printf '%s\n' "$_sec" | grep -q 'User 0:'; then
      p "  · XSOF 组件：查询结果中未找到目标组件（$_device；不代表其他组件不存在）"
    else
      p "  $W XSOF 组件查询失败或结果不明（$_device），无法判断目标组件是否存在。"
      warn=$((warn+1))
    fi
  elif [ "$_xd" -ge "$_xp" ]; then
    p "  $W 已识别的 XSOF 涉诈检测组件已停用（$_xd/$_xp），可能影响反诈预警。"
    warn=$((warn+1))
  elif [ "$_xd" -gt 0 ]; then
    p "  $W 已识别的 XSOF 涉诈检测组件部分停用（$_xd/$_xp），可能影响反诈预警。"
    warn=$((warn+1))
  else
    p "  · 已识别的 XSOF 涉诈检测组件：未停用（$_xp 个；运行状态未确认）"
  fi
else
  p "  $W 找不到 system.sh，无法检查"
  warn=$((warn+1))
fi

p ""
p "=========================================="
p " 结果：正常 $ok 项 · 警告 $warn 项 · 异常 $bad 项"
p "  统计的是带标记结果，不是功能数量；未开启的可选功能未自动算异常。"
if [ "$bad" -eq 0 ]; then
  p " $W 未发现标记为异常的项目；警告和未实测项目不能视为功能已生效"
else
  p " $N 有 $bad 项需要处理，见上面标 ✗ 的条目"
fi
p "=========================================="
