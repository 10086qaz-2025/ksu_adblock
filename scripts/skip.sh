#!/system/bin/sh
# 开屏广告自动跳过（拦截失败时的兜底，思路类似「李跳跳」）：
# 只在所选应用刚切到前台的几秒内，读取界面控件，找到「跳过」按钮并点击。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
. "$MODDIR/scripts/powerlib.sh"
pid_alive() { kill -0 "$1" 2>/dev/null && ! grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null; }
APPS=$DATA/skip_apps.txt; RULES=$DATA/skip_rules.txt; LOG=$DATA/skip.log; XML=$DATA/skip_ui.xml
mkdir -p "$DATA"; touch "$APPS" "$RULES" "$LOG"
BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BB=$p && break; done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi
NICE=; command -v nice >/dev/null 2>&1 && NICE="nice -n 10"

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; tail -n 100 "$LOG" > "$LOG.t" && cat "$LOG.t" > "$LOG"; rm -f "$LOG.t"; }
nap() { sleep "$1" 2>/dev/null || sleep 1; }

# 输入：uiautomator 导出的 XML；输出：「x y 标签」。取面积最小的匹配控件（真正的按钮），忽略占屏幕 25% 以上的大容器
find_skip() { # xml pkg 额外关键词(空格分隔)
  tr '\n' ' ' < "$1" | sed 's/<node /\n<node /g' | $AWK -v P="$2" -v K="$3" '
  function attr(n,  s){ if (match($0, n "=\"[^\"]*\"")) return substr($0, RSTART+length(n)+2, RLENGTH-length(n)-3); return "" }
  BEGIN{ nk=split(K,kw," ")
    # 危险词黑名单：命中绝不点（与无障碍 APK 保持一致，防止误点支付/删除/跳过更新等）
    nb=split("支付 付款 购买 充值 开通 订购 确认订单 提交订单 删除 卸载 注销 退出登录 清除数据 重置 格式化 恢复出厂 安装 允许 同意 授权 确定 确认 下一步 立即升级 跳过更新 跳过实名 跳过绑定 跳过登录 跳过引导 跳过教程 跳过新手 跳过任务 跳过签到 跳过领取 跳过验证 跳过认证 跳过完善 跳过设置 不再提醒 暂不 稍后 下次再说 我知道了 立即体验 立即开始 开始使用 去开启 去设置 去登录 去绑定", block, " ")
  }
  /^<node / {
    b=attr("bounds"); gsub(/[\[\]]/," ",b); gsub(/,/," ",b); if (split(b,a," ")<4) next
    l=a[1]; tp=a[2]; r=a[3]; bt=a[4]
    if (!sw) { sw=r-l; sh=bt-tp }
    if (attr("package")!=P) next
    area=(r-l)*(bt-tp); if (area<=0 || area>0.25*sw*sh) next
    t=attr("text"); d=attr("content-desc"); id=attr("resource-id")
    lt=tolower(t); ld=tolower(d); li=tolower(id); hit=0
    if (length(t)<=16 && (lt ~ /skip/ || t ~ /跳过/ || t ~ /跳過/)) hit=1
    else if (length(d)<=16 && (ld ~ /skip/ || d ~ /跳过/ || d ~ /跳過/)) hit=1
    else if (li ~ /skip/) hit=1
    # 关键词只比「可见文字」：资源 id 常和文字不相关（coolapk_card_view），
    # 一起比会命中整页列表卡片造成乱点（与 APK 同步收紧）。
    else for (i=1;i<=nk;i++) { k=tolower(kw[i]); if (k!="" && (index(lt,k)||index(ld,k))) hit=1 }
    # 危险词过滤：按钮文字命中黑名单就跳过（防止误点支付/删除/跳过更新等）
    if (hit) {
      dang=0
      for (di=1; di<=nb; di++) { if (block[di]!="" && (index(t,block[di])||index(d,block[di]))) { dang=1; break } }
      if (dang) hit=0
    }
    if (hit && (best=="" || area<barea)) { best=int((l+r)/2) " " int((tp+bt)/2); barea=area; lab=t d id; gsub(/ /,"_",lab) }
  }
  END{ if (best!="") print best " " lab }'
}

skip_routine() { # 包名
  pkg=$1
  kws=$($AWK -F'|' -v p="$pkg" '$1==p && substr($2,1,1)!="@" {printf "%s ", $2}' "$RULES")
  coord=$($AWK -F'|' -v p="$pkg" '$1==p && substr($2,1,1)=="@" {print substr($2,2); exit}' "$RULES")
  start=$(date +%s); tapped_coord=0
  power_load                                           # 读取界面次数按省电档位（P_TRIES）
  nap 0.6
  tries=0
  while [ $tries -lt "${P_TRIES:-5}" ] && [ $(( $(date +%s) - start )) -lt 8 ]; do      # 读取次数按档位，且不超过 8 秒
    [ -s "$APPS" ] || return 0                                             # 列表被清空：马上停止
    tries=$((tries+1)); rm -f "$XML"; $NICE uiautomator dump "$XML" >/dev/null 2>&1
    if [ -s "$XML" ]; then
      grep -q "package=\"$pkg\"" "$XML" || return 0                      # 已离开该应用
      hit=$(find_skip "$XML" "$pkg" "$kws")
      if [ -n "$hit" ]; then
        x=${hit%% *}; rest=${hit#* }; y=${rest%% *}; label=${rest#* }
        input tap "$x" "$y"; sh "$MODDIR/scripts/stats.sh" skipadd; log "已跳过 $pkg 点击($x,$y) $label"; return 0
      fi
    fi
    if [ -n "$coord" ] && [ $tapped_coord = 0 ] && [ $(( $(date +%s) - start )) -ge 2 ]; then
      sz=$(wm size 2>/dev/null | tail -n 1 | sed 's/.*: *//'); W=${sz%x*}; H=${sz#*x}
      case "$W$H" in ''|*[!0-9]*) ;; *)
        cx=$($AWK -v w="$W" -v r="${coord%,*}" 'BEGIN{printf "%d", w*r}'); cy=$($AWK -v h="$H" -v r="${coord#*,}" 'BEGIN{printf "%d", h*r}')
        input tap "$cx" "$cy"; tapped_coord=1; sh "$MODDIR/scripts/stats.sh" skipadd; log "坐标点击 $pkg ($cx,$cy)"; return 0 ;;
      esac
    fi
    nap 0.8
  done
  log "未找到跳过按钮 $pkg（可在自定义规则里添加关键词或坐标）"
}

# 从事件日志里取出前台应用包名（输出：每行一个包名）
pkg_of() { sed -n 's/.*[[,]\([A-Za-z][A-Za-z0-9_]*\(\.[A-Za-z0-9_]\{1,\}\)\{1,\}\)\/.*/\1/p'; }

case "$1" in
  apply) sh "$MODDIR/scripts/guard.sh" ensure ;;
  # 兼容旧版调用（2.9.1 及之前是独立 daemon 循环）。现在事件监听统一由
  # fgwatch.sh（logcat 阻塞式）+ guard.sh 按需拉起，这里只做转发，避免重复起进程。
  daemon) sh "$MODDIR/scripts/guard.sh" ensure ;;
  stop)  : > "$APPS"; sh "$MODDIR/scripts/guard.sh" ensure ;;
  status)
    sh "$MODDIR/scripts/guard.sh" status | sed -n 's/^skip=/daemon=/p'
    n=$(grep -c . "$APPS" 2>/dev/null); echo apps=${n:-0}
    if logcat -b events -d -t 1 >/dev/null 2>&1; then echo events=1; else echo events=0; fi
    if command -v uiautomator >/dev/null 2>&1; then echo ui=1; else echo ui=0; fi
    # 诊断：告诉用户「跳过一直是 0」到底卡在哪一环
    _sk=0; [ -f "$DATA/stats/skips" ] && _sk=$(cat "$DATA/stats/skips" 2>/dev/null)
    _lg=$([ -s "$LOG" ] && tail -n1 "$LOG" 2>/dev/null)
    echo skips=${_sk:-0}
    if [ "${n:-0}" -eq 0 ]; then
      echo why=no-apps
    elif [ "$_sk" = "0" ] && [ -z "$_lg" ]; then
      echo why=not-triggered
    elif [ -n "$_lg" ]; then
      case "$_lg" in
        *未找到*) echo why=not-found ;;
        *已跳过*|*坐标点击*) echo why=working ;;
        *) echo why=unknown ;;
      esac
    else
      echo why=unknown
    fi ;;
  log) tail -n 8 "$LOG" ;;
  routine) skip_routine "$2" ;;
  find) find_skip "$2" "$3" "$4" ;;
  pkg) pkg_of ;;
  *) echo "usage: skip.sh apply|stop|daemon|status|log|routine <pkg>" ;;
esac
