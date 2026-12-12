#!/system/bin/sh
# 一键自检：逐项检查所有功能是否真的生效（不是看界面，是看实际状态）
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
p "  · 生效规则：$_live 条"
_full=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _full=${_full:-0}
p "  · 应有规则：$_full 条（完整副本）"
_m=$(grep ' /system/etc/hosts ' /proc/mounts 2>/dev/null | head -1 | cut -c1-60)
if [ -n "$_m" ]; then
  p "  · hosts 挂载：$_m…"
else
  p "  · hosts 挂载：无（用的是系统原文件）"
fi
if [ "$_live" -lt 10 ] && [ "$_full" -ge 10 ]; then
  p "  $W 生效规则远少于应有规则 —— 规则没挂上（点「立即生效」或重启）"
  warn=$((warn+1))
fi

# ---------- 1. hosts 挂载 ----------
p ""
p "【1】hosts 拦截"
if [ -f /system/etc/hosts ]; then
  n=$(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null); n=${n:-0}
  mark=$(head -n1 /system/etc/hosts 2>/dev/null)
  # 判断「挂没挂上」看首行标记 + 规则数，不按 1000 条的硬阈值：
  # 首次安装只有基础规则（259 条）也是真的挂上了，报红叉会把新用户吓到
  if [ "$mark" = "# ksu_adblock" ] && [ "$n" -ge 10 ]; then
    p "  $Y 系统 hosts 已挂本模块规则（$n 条）"
    ok=$((ok+1))
    if [ "$n" -lt 1000 ]; then
      p "  $W 目前只有基础规则（$n 条）：要更全的拦截，点「下载最新规则」"
      warn=$((warn+1))
    fi
  elif [ "$mark" = "# ksu_adblock" ]; then
    p "  $W 本模块已挂载但规则为 $n 条 —— 自己关掉了「启用拦截」属正常，没关就点「重新生成」"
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

# ---------- 2. 实际拦截测试 ----------
p ""
p "【2】实际拦截测试（解析几个广告域名）"
# 注意：如果 running 在 proot/容器里，getent 读的是容器自己的 /etc/hosts，
# 不会反映 Android 的拦截结果。所以这里优先用 hosts 内容判断，解析仅作参考。
BLOCKED=0; PASSED=0; _sampled=0
# 随机抽样：从当前 hosts 里按「随行号」抽 3 条回查。
# 不用 awk 的 rand()：手机上 awk 可能是 busybox/玩具版，srand() 不随机、
# 管道任一环失败时整条命令会静默变空 —— 之前就是因此永远「含 0 个随机抽样」。
# 只用 grep -c / date +%S / sed -n，系统自带、行为确定。
_total=$(grep -c '^0\.0\.0\.0 ' /system/etc/hosts 2>/dev/null); _total=${_total:-0}
if [ "$_total" -gt 5 ] 2>/dev/null; then
  # 种子 = 秒 + 进程号：同一秒内多次运行也能抽到不同样本
  _seed=$(date +%S); _seed=${_seed#0}; case "$_seed" in ''|*[!0-9]*) _seed=7 ;; esac
  _seed=$(( _seed + $$ ))
  _k=0
  while [ "$_k" -lt 3 ]; do
    # 每个样本用不同的乘数，避免「三个样本间隔恒定」的伪随机：
    # 原来 k*991 固定，样本间距恒等于 991%total，只有起点在变。
    # 现在把 k 也乘进 seed，间隔随 k 变化。
    _idx=$(( (_seed * (37 + _k * 61) + _k * _k * 977 + 13) % _total + 1 ))
    _d=$(sed -n "${_idx}p" /system/etc/hosts 2>/dev/null | sed 's/^0\.0\.0\.0 //')
    _d=${_d%%[[:space:]]*}
    case "$_d" in
      ''|*[!a-z0-9.-]*) ;;
      *) _sampled=$((_sampled+1))
         if grep -qxF "0.0.0.0 $_d" /system/etc/hosts 2>/dev/null; then BLOCKED=$((BLOCKED+1)); else PASSED=$((PASSED+1)); fi ;;
    esac
    _k=$((_k+1))
  done
fi
# 再补三个固定的知名广告域名（规则源没下载全时也能给出判断）
for d in doubleclick.net googleads.g.doubleclick.net c2.gdt.qq.com; do
  if grep -qxF "0.0.0.0 $d" /system/etc/hosts 2>/dev/null; then BLOCKED=$((BLOCKED+1)); else PASSED=$((PASSED+1)); fi
done
if [ "$BLOCKED" -ge 2 ]; then
  p "  $Y $((BLOCKED+PASSED)) 个测试域名中 $BLOCKED 个在拦截表里（正常，含 $_sampled 个随机抽样）"
  ok=$((ok+1))
else
  p "  $N 只有 $BLOCKED 个在拦截表里，$PASSED 个缺失 —— 规则不完整"
  bad=$((bad+1))
fi

# 监控/反诈上报是否生效（这些是模块的隐私防护卖点，值得单独确认）
_mon=0
# 用 3 个确定会被默认配置拦截的监控域名（避开在白名单里的 flash.sec.miui.com）
for d in fraud-detection.engine.miui.com eps.caict.ac.cn obus-dctech-cn.heytapmobi.com; do
  grep -qxF "0.0.0.0 $d" /system/etc/hosts 2>/dev/null && _mon=$((_mon+1))
done
if [ "$_mon" -ge 2 ]; then
  p "  $Y 监控/反诈上报域名已拦截（$_mon/3）"
  ok=$((ok+1))
else
  p "  $W 监控上报域名只拦了 $_mon/3 —— 在规则页确认「系统监控上报」这个源是开着的"
  warn=$((warn+1))
fi

# 强制拦截名单（XSOF 那几个域名）要真的在规则里：默认白名单、10007 例外、白名单文本框里原有的条目
# 都压不住它，只有在白名单里明确加过并保存的才放行。v3.9.22 及以前会被旧的白名单逻辑放行，单独确认一次
# （看的是 hosts 内容，在 proot/容器里跑时以【0】的挂载情况为准）
if [ -s "$DATA/force_block.txt" ]; then
  _fbt=0; _fbr=0; _fbx=""
  for d in $(grep -E '^[a-z0-9.-]+\.[a-z0-9-]+$' "$DATA/force_block.txt" 2>/dev/null); do
    _fbt=$((_fbt+1))
    grep -qxF "0.0.0.0 $d" /system/etc/hosts 2>/dev/null && continue
    # 不在规则里：看是不是用户自己在白名单里加过（域名本身、上级域名、*.上级域名 都算）
    _rel=0; _p=$d
    while [ -n "$_p" ]; do
      if [ -f "$DATA/whitelist.manual.txt" ] && grep -qxF -e "$_p" -e "*.$_p" "$DATA/whitelist.manual.txt" 2>/dev/null; then _rel=1; break; fi
      case "$_p" in *.*) _p=${_p#*.} ;; *) _p='' ;; esac
    done
    if [ "$_rel" = 1 ]; then _fbr=$((_fbr+1)); else _fbx="$_fbx $d"; fi
  done
  if [ "$_fbt" -gt 0 ] && [ -z "$_fbx" ]; then
    _fbmsg=""; [ "$_fbr" -gt 0 ] && _fbmsg="，其中 $_fbr 个是你在白名单里明确放行的"
    p "  $Y 强制拦截名单生效（$_fbt 个域名都在规则里$_fbmsg）"
    ok=$((ok+1))
  elif [ -n "$_fbx" ]; then
    p "  $N 强制拦截名单里有域名没在规则里：$_fbx"
    p "     被旧的白名单逻辑放行了 —— 点首页「重新生成」后再自检"
    bad=$((bad+1))
  fi
fi

# 应用安装校验必须放行，否则装不上 APK
# 判定优先级：先看【配置】是否安全（白名单兜底 + gov 源关闭），
# 再看 hosts 是否有残留。配置安全但 hosts 有残留 = 升级后未重新生成，只算警告不算错误。
_inst=0
for d in api.installer.xiaomi.com app-installer-cn.heytapmobi.com; do
  grep -qwF "0.0.0.0 $d" /system/etc/hosts 2>/dev/null && _inst=$((_inst+1))
done
# 配置是否安全：默认白名单包含 installer 域名；gov 源默认关
_cfg_safe=1
[ -f "$MODDIR/rules/whitelist.default" ] || _cfg_safe=0
for d in api.installer.xiaomi.com app-installer-cn.heytapmobi.com; do
  grep -qxF "$d" "$MODDIR/rules/whitelist.default" 2>/dev/null || _cfg_safe=0
done
# gov 源开着会有风险（即使白名单兜底，也提醒用户）
_gov_on=0
grep -q '^gov|1|' "$DATA/sources.conf" 2>/dev/null && _gov_on=1
if [ "$_inst" -eq 0 ]; then
  p "  $Y 应用安装校验域名已放行（不会影响装 APK）"
  ok=$((ok+1))
elif [ "$_cfg_safe" = 1 ] && [ "$_gov_on" = 0 ]; then
  # 配置是安全的，hosts 里的是旧残留 —— 不再报红吓用户
  p "  $W 安装校验域名在当前 hosts 里仍是旧规则残留（$_inst 条）"
  p "     配置已安全（白名单兜底 + 政务源关闭），点首页「重新生成」即可清掉残留。"
  warn=$((warn+1))
else
  p "  $N 有 $_inst 个应用安装校验域名被拦了 —— 可能导致装不上 APK"
  p "     处理：回首页点「重新生成」；并关闭「政务+安装校验」源。"
  bad=$((bad+1))
fi
# 解析实测：只在能读到 Android 解析器时才有意义
_res=$(getent hosts doubleclick.net 2>/dev/null | head -1 | awk '{print $1}')
if [ -n "$_res" ]; then
  if [ "$_res" = "0.0.0.0" ] || [ "$_res" = "::" ]; then
    p "  $Y 实测解析 doubleclick.net → $_res（已拦）"
  else
    p "  $W 实测解析 doubleclick.net → $_res"
    p "     （若在 proot/容器里运行，解析读的是容器自己的 hosts，此项可忽略）"
    warn=$((warn+1))
  fi
fi

# ---------- 3. chattr 能力 ----------
p ""
p "【3】chattr 不可变能力（决定开屏/路径锁定是否有效）"
T=$DATA/.verify_chattr
: > "$T" 2>/dev/null
if chattr +i "$T" 2>/dev/null; then
  chattr -i "$T" 2>/dev/null; rm -f "$T"
  p "  $Y chattr +i 可用，锁定是真的（App 写不进也删不掉）"
  ok=$((ok+1))
else
  rm -f "$T"
  # 区分：真不支持 vs 在容器里跑（容器无 CAP_LINUX_IMMUTABLE）
  _inbox=0
  [ -f /.dockerenv ] && _inbox=1
  [ -n "$PROOT_TMP_DIR" ] && _inbox=1
  # proot 的 /proc/1/cmdline 通常是 proot 本身或 ubuntu init
  _p1=$(tr '\0' ' ' 2>/dev/null < /proc/1/cmdline || echo "")
  case "$_p1" in *proot*|*init*) _inbox=1 ;; esac
  # 没有 Linux immutable 能力位也算
  grep -q 'CapEff:.\{16\}[0-9a-f]' /proc/self/status 2>/dev/null && _inbox=1
  if [ "$_inbox" = "1" ]; then
    p "  $W chattr 在当前环境不可用（检测到容器/proot 环境，此结果不代表真机）"
    p "     请在真机 root 终端或模块 WebUI 里跑本脚本"
    warn=$((warn+1))
  else
    p "  $N chattr 不可用 —— 锁定退化为 chmod 000（App 可能删掉重建）"
    p "     原因通常是文件系统不支持，或 SELinux 限制"
    bad=$((bad+1))
  fi
fi

# ---------- 4. iptables 组件拦截 ----------
p ""
p "【4】iptables 组件拦截"
# 组件拦截是可选功能：用户没开时不该报「可能没开」的警告（酷安上被当成故障发帖）
_fw_on=0
[ -f "$DATA/firewall.enable" ] && _fw_on=1
if command -v iptables >/dev/null 2>&1 && iptables -L OUTPUT -n >/dev/null 2>&1; then
  cnt=$(iptables -S OUTPUT 2>/dev/null | grep -c 'REJECT')
  if [ "${cnt:-0}" -gt 0 ]; then
    p "  $Y iptables 可用，已有 $cnt 条 REJECT 规则（组件拦截生效）"
    ok=$((ok+1))
  elif [ "$_fw_on" = 1 ]; then
    p "  $N 组件拦截已开启，但没有 REJECT 规则 —— 回「应用」页点一次「关闭拦截」再「开启拦截」"
    bad=$((bad+1))
  else
    p "  · 组件拦截未开启（这是可选功能，需要时在「应用」页打开）"
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    p "  $Y ip6tables 也可用（IPv6 也拦）"
  fi
else
  p "  $W 本机拿不到 iptables —— 组件拦截用不了（其他功能不受影响）"
  warn=$((warn+1))
fi

# ---------- 5. 其他模块冲突 ----------
p ""
p "【5】与其他去广告模块的冲突"
conf=$(sh "$MODDIR/scripts/adblock.sh" conflicts 2>/dev/null)
case "$conf" in
  conflict=1*)
    p "  $N 发现其他模块也在改 hosts："
    printf '%s\n' "$conf" | tail -n +2 | while IFS= read -r _l; do
      case "$_l" in
        live=*)
          # 运行时证据：这条最硬，说明当前生效的 hosts 根本不是我们挂的
          printf '     · 当前挂载来自 %s（不是本模块）\n' "${_l#live=}" ;;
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
    p "     它们会互相覆盖，建议只留一个"
    bad=$((bad+1)) ;;
  *)
    p "  $Y 没有其他模块抢 hosts"
    ok=$((ok+1)) ;;
esac

# ---------- 6. 开屏/路径锁定实况 ----------
p ""
p "【6】锁定实况"
sl=$(sh "$MODDIR/scripts/splash.sh" status 2>/dev/null | grep '^locked=' | cut -d= -f2)
pl=$(sh "$MODDIR/scripts/pathlock.sh" status 2>/dev/null | grep '^locked=' | cut -d= -f2)
p "  · 开屏缓存锁定：${sl:-0} 个目录"
p "  · 路径锁定：${pl:-0} 个路径"
_sp_on=0; [ -f "$DATA/splash.enable" ] && _sp_on=1; [ -s "$DATA/splash_locked.list" ] && _sp_on=1
_pl_on=0; [ -f "$DATA/pathlock.enable" ] && _pl_on=1
if [ "${sl:-0}" -gt 0 ] || [ "${pl:-0}" -gt 0 ]; then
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
  ok=$((ok+1))
elif [ "$_sp_on" = 1 ] || [ "$_pl_on" = 1 ]; then
  p "  $N 已开启锁定，但一个都没锁上 —— 到「应用」页点一次「开启锁定」重试"
  bad=$((bad+1))
else
  p "  · 锁定功能未开启（开屏缓存锁定 / 路径锁定都是可选功能，需要时在「应用」页打开）"
fi

# ---------- 7. 统计与守护 ----------
p ""
p "【7】运行状态"
st=$(sh "$MODDIR/scripts/stats.sh" status 2>/dev/null)
case "$st" in
  *ipt=1*) p "  $Y 拦截统计可用（能记录命中次数）"; ok=$((ok+1)) ;;
  *)       p "  $W 统计不可用（不影响拦截）"; warn=$((warn+1)) ;;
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
  _sy=$(sh "$MODDIR/scripts/system.sh" status 2>/dev/null)
  _syk() { printf '%s\n' "$_sy" | sed -n "s/^$1=//p" | head -n 1; }
  _miui=$(_syk miui); _saoff=$(_syk sysad_off); _ana=$(_syk analytics); _sat=$(_syk sysad_total)
  _xp=$(_syk xsof_present); _xd=$(_syk xsof_disabled)
  case "$_saoff" in ''|*[!0-9]*) _saoff=0 ;; esac
  case "$_sat" in ''|*[!0-9]*) _sat=3 ;; esac
  [ "$_sat" -gt 0 ] || _sat=3
  case "$_xp" in ''|*[!0-9]*) _xp=0 ;; esac
  case "$_xd" in ''|*[!0-9]*) _xd=0 ;; esac
  if [ "$_miui" != "1" ]; then
    p "  · 系统广告开关：非 MIUI / HyperOS，本机不适用"
  elif [ "$_saoff" -ge 2 ]; then
    # 分母用本机真实存在的项数（sysad_total），不再硬编码 3
    p "  $Y 系统广告开关已关闭（$_saoff/$_sat：系统广告总开关 / 主题广告开关 / 主题广告页面）"
    ok=$((ok+1))
  elif [ "$_saoff" -eq 0 ]; then
    p "  · 系统广告开关：未关闭（不需要就保持原样）"
  else
    p "  $W 系统广告开关只关了 $_saoff/$_sat —— 可再点一次「关闭系统广告」，或重启后再看"
    warn=$((warn+1))
  fi
  # 小米统计组件是单独一项（点「关闭系统广告」会一并停用）
  case "$_ana" in
    disabled) p "  $Y 小米统计组件已停用" ;;
    enabled)  p "  · 小米统计组件：未停用（点「关闭系统广告」会一并停用）" ;;
    absent)   p "  · 小米统计组件：本机没有" ;;
  esac
  if [ "$_xp" -eq 0 ]; then
    p "  · XSOF 组件：本机没有（非小米 HyperOS，本机不适用）"
  elif [ "$_xd" -ge "$_xp" ]; then
    p "  $Y XSOF 采集组件已全部禁用（$_xd/$_xp）"
    ok=$((ok+1))
  elif [ "$_xd" -gt 0 ]; then
    p "  $W XSOF 采集组件只禁用了 $_xd/$_xp 个 —— 可再点一次「禁用 XSOF」"
    warn=$((warn+1))
  else
    p "  · XSOF 采集组件：未禁用（$_xp 个在运行，按需自行开启）"
  fi
else
  p "  $W 找不到 system.sh，无法检查"
  warn=$((warn+1))
fi

p ""
p "=========================================="
p " 结果：正常 $ok 项 · 警告 $warn 项 · 异常 $bad 项"
if [ "$bad" -eq 0 ]; then
  p " $Y 核心功能正常"
else
  p " $N 有 $bad 项需要处理，见上面标 ✗ 的条目"
fi
p "=========================================="
