#!/system/bin/sh
# 开屏广告缓存锁定 —— 移植自 XGuard v0.8.7（作者 Xuan）features/shield/lib.sh 的 splash_* 部分。
# 规则表来自 liuzq2002/Adguard-Home-For-Magisk-Mod 的 scripts/NoAdsService.sh（commit 0a0717ba）。
# 原理：把开屏/广告缓存目录清空后 chattr +i 设为不可变，App 写不进素材，也删不掉目录。
#   目录 → 清空后设不可变；文件 → 清空后设不可变。
#   @sdcard: 前缀走真实路径 /data/media/0（/sdcard 是 FUSE，chattr 无效）。
#   目标上级目录不存在就跳过，不会以 root 身份乱建目录。
#   锁住后 App 若需要重装/更新该目录，用 unlock 解锁。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
RULES=$MODDIR/rules/splash.rules
USERR=$DATA/splash_user.rules
SKIPF=$DATA/splash_skip.txt
LOCKED=$DATA/splash_locked.list
mkdir -p "$DATA"
touch "$USERR" "$SKIPF" "$LOCKED"

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done

# chattr / lsattr：优先系统自带（toybox 有），再退回 busybox
chat() { chattr "$@" 2>/dev/null || toybox chattr "$@" 2>/dev/null || { [ -n "$BB" ] && $BB chattr "$@" 2>/dev/null; }; }
lsat() { lsattr -d "$1" 2>/dev/null || toybox lsattr -d "$1" 2>/dev/null || { [ -n "$BB" ] && $BB lsattr -d "$1" 2>/dev/null; }; }
# 批量查 immutable：一次 lsattr -d 处理多个路径，只输出带 i 标志的路径。
# 逐条调用在 48 条规则上要 fork 几十次（手机上 1~2 秒），批量只需一次。
lsat_multi() { # <路径清单文件>
  _files=$(cat "$1" 2>/dev/null | tr '\n' ' ')
  [ -n "$_files" ] || return 0
  # shellcheck disable=SC2086
  { lsattr -d $_files 2>/dev/null || toybox lsattr -d $_files 2>/dev/null || { [ -n "$BB" ] && $BB lsattr -d $_files 2>/dev/null; }; } \
    | while read -r _attrs _path; do
        case "$_attrs" in *i*) printf '%s\n' "$_path" ;; esac
      done
}

capable() {
  # 探针放在真实锁定目标所在的同一类文件系统（/data），避免在 tmpfs 上误判为"不可用"
  _probe=$DATA/.chattr_probe
  : > "$_probe" 2>/dev/null || return 1
  if chat +i "$_probe" 2>/dev/null; then
    chat -i "$_probe" 2>/dev/null
    rm -f "$_probe"
    return 0
  fi
  rm -f "$_probe"
  return 1
}

_c() {   # <文件...>：非空行总数（没有文件时输出 0）
  _n=0
  for _f in "$@"; do
    [ -f "$_f" ] || continue
    _k=$(grep -c . "$_f" 2>/dev/null); _n=$((_n + ${_k:-0}))
  done
  echo "$_n"
}

valid_pkg() { case "$1" in ''|*[!A-Za-z0-9._]*) return 1 ;; esac; case "$1" in *.*.*) ;; *.*) ;; *) return 1 ;; esac; return 0; }
valid_rel() {
  case "$1" in ''|/*|*..*) return 1 ;; esac
  case "$1" in *' '*|*"$(printf '\t')"*) return 1 ;; esac
  return 0
}

target_of() {   # <pkg> <rel> → _sb（App 目录）_st（目标）
  case "$2" in
    @sdcard:*) _sb=/data/media/0/Android/data/$1; _st=$_sb/${2#@sdcard:} ;;
    *)         _sb=/data/data/$1;                 _st=$_sb/$2 ;;
  esac
}

immutable() {
  _la=$(lsat "$1") || return 1
  case "${_la%% *}" in *i*) return 0 ;; esac
  return 1
}

is_weak() { [ -f "$1" ] && [ ! -s "$1" ] && [ "$(stat -c %a "$1" 2>/dev/null)" = 400 ]; }

lock_one() {   # <App 目录> <目标>；0 = 已锁
  _b=$1; _t=$2; _par=${_t%/*}
  [ -d "$_b" ] || return 1                       # App 没装
  _realbase=$(readlink -f "$_b")
  _walk=$_b; _rest=${_par#"$_b"}
  while [ -n "$_rest" ]; do
    _rest=${_rest#/}; _part=${_rest%%/*}; _walk=$_walk/$_part
    case "$_rest" in */*) _rest=${_rest#*/} ;; *) _rest= ;; esac
    [ ! -L "$_walk" ] || return 1
    if [ ! -d "$_walk" ]; then
      _parent=${_walk%/*}
      mkdir "$_walk" 2>/dev/null || return 1
      chown "$(stat -c %u:%g "$_parent")" "$_walk" 2>/dev/null
      chmod "$(stat -c %a "$_parent")" "$_walk" 2>/dev/null
      _pc=$(ls -Zd "$_parent" 2>/dev/null | awk '{print $1}'); [ -n "$_pc" ] && chcon "$_pc" "$_walk" 2>/dev/null
    fi
  done
  [ ! -L "$_t" ] || return 1
  case "$(readlink -f "$_par")/" in "$_realbase"/*) ;; *) return 1 ;; esac   # 不许跑到 App 目录外
  immutable "$_t" && return 0
  is_weak "$_t" && return 0
  _own=$(stat -c %u:%g "$_par" 2>/dev/null); _ctx=$(ls -Zd "$_par" 2>/dev/null | awk '{print $1}')
  if [ -d "$_t" ]; then
    # 和 pathlock 保持一致：不直接 rm -rf，先移到回收站保留 7 天。
    # 开屏缓存清单虽然是精选 + discover 有正则校验，但万一某条规则误命中
    #（比如某个 App 把正常图片放在 splash_* 目录里），删了就无法恢复。
    _trash="$DATA/splash.trash/$(date +%F)"
    mkdir -p "$_trash" 2>/dev/null
    _bn=$(printf '%s' "$_t" | sed 's#^/##; s#/#_#g')
    if [ -n "$(ls -A "$_t" 2>/dev/null)" ] && [ -d "$_trash" ]; then
      mkdir -p "$_trash/$_bn" 2>/dev/null
      mv "$_t"/* "$_trash/$_bn/" 2>/dev/null
      mv "$_t"/.[!.]* "$_trash/$_bn/" 2>/dev/null
    fi
    find "$DATA/splash.trash" -maxdepth 1 -type d -mtime +7 -exec rm -rf {} + 2>/dev/null
  elif [ -f "$_t" ]; then : > "$_t"
  else mkdir "$_t" 2>/dev/null || return 1; fi
  [ -n "$_own" ] && chown "$_own" "$_t" 2>/dev/null
  case "$_ctx" in u:*) chcon "$_ctx" "$_t" 2>/dev/null ;; esac
  chat +i "$_t" && return 0
  # 文件系统不支持 chattr：退回空文件占位（弱，App 可能自己删掉）
  if [ ! -f "$_t" ]; then rm -rf "$_t"; : > "$_t"; [ -n "$_own" ] && chown "$_own" "$_t" 2>/dev/null; fi
  chmod 0400 "$_t"
  touch "$DATA/chattr.warn"
  return 0
}

unlock_one() {   # <目标>
  [ -e "$1" ] || return 0
  # 只处理本模块锁过的对象：带 immutable，或权限 400（弱锁占位文件）。
  # 其他空文件一律不动 —— 避免卸载时误删 App 自己的正常空文件。
  _imm=0; immutable "$1" && _imm=1
  _mode=$(stat -c %a "$1" 2>/dev/null)
  # 400 / 0400 / 0（部分环境 chmod 0400 后显示为 0）都算弱锁
  case "$_mode" in 400|0400|0|00|000) _weak=1 ;; *) _weak=0 ;; esac
  [ "$_imm" = 0 ] && [ "$_weak" = 0 ] && return 0
  chat -i "$1" 2>/dev/null
  # 弱锁是「空文件 + 0400」，解锁后删掉，让 App 能重新建目录
  if [ -f "$1" ] && [ ! -s "$1" ] && [ "$_weak" = 1 ]; then rm -f "$1"; fi
  return 0
}

rules() {   # 输出「包名 路径」，内置 + 用户自定义，去重
  cat "$RULES" "$USERR" 2>/dev/null | sed 's/#.*//' | awk 'NF>=2 {p=$1; r=$2; k=p" "r; if(!(k in s)){s[k]=1; print p, r}}'
}

skipped() {   # <pkg> <rel>
  [ -s "$SKIPF" ] || return 1
  awk -v p="$1" -v r="$2" '$1==p && ($2==r || NF==1) {f=1} END {exit !f}' "$SKIPF"
}

apply() {   # [包名]：按规则表锁定；参数限定单个包
  _ll=$DATA/splash_apply.$$
  : > "$_ll"
  rules | while read -r pkg rel; do
    [ -n "${1:-}" ] && [ "$pkg" != "$1" ] && continue
    valid_pkg "$pkg" && valid_rel "$rel" || continue
    skipped "$pkg" "$rel" && continue
    target_of "$pkg" "$rel"
    # lock_one 返回 0 = 目标现在存在并且锁上了（本来就在的清空后上锁；App 装了但目录还没建的，
    # 先建一个空目录再上锁，App 以后就写不进去）。没装的 App 返回 1，不会进清单
    lock_one "$_sb" "$_st" && printf '%s %s\n' "$pkg" "$rel" >> "$_ll"
  done
  if [ -n "${1:-}" ]; then awk -v p="$1" '$1!=p' "$LOCKED" 2>/dev/null >> "$_ll"; fi
  sort -u "$_ll" > "$_ll.s"; cat "$_ll.s" > "$LOCKED"; rm -f "$_ll" "$_ll.s"
  wc -l < "$LOCKED" | tr -d ' '
}

unlock() {   # <包名> [路径]：解锁并加入跳过名单，之后 apply 不再锁它
  pkg=$1; rel=${2:-}
  valid_pkg "$pkg" || { echo bad; return 1; }
  if [ -n "$rel" ]; then
    valid_rel "$rel" || { echo bad; return 1; }
    target_of "$pkg" "$rel"; unlock_one "$_st"
    grep -qxF "$pkg $rel" "$SKIPF" || echo "$pkg $rel" >> "$SKIPF"
    awk -v p="$pkg" -v r="$rel" '!($1==p && $2==r)' "$LOCKED" > "$LOCKED.n" 2>/dev/null; cat "$LOCKED.n" > "$LOCKED" 2>/dev/null; rm -f "$LOCKED.n"
  else
    rules | while read -r p r; do
      [ "$p" = "$pkg" ] || continue
      target_of "$p" "$r"; unlock_one "$_st"
    done
    grep -qxF "$pkg" "$SKIPF" || echo "$pkg" >> "$SKIPF"
    awk -v p="$pkg" '$1!=p' "$LOCKED" > "$LOCKED.n" 2>/dev/null; cat "$LOCKED.n" > "$LOCKED" 2>/dev/null; rm -f "$LOCKED.n"
  fi
  echo ok
}

unlockall() {
  while read -r pkg rel; do
    [ -n "$pkg" ] || continue
    target_of "$pkg" "$rel"; unlock_one "$_st"
  done < "$LOCKED"
  rules | while read -r p r; do target_of "$p" "$r"; unlock_one "$_st"; done
  : > "$LOCKED"
  echo ok
}

list() {
  # 以前每条规则都 fork 好几次（lsattr + stat + du），48 条规则在手机上要 4~8 秒；
  # 管理器执行界面的命令是串行的，这一条就把应用页后面所有状态查询全堵住 —— 「卡死」的真因之一。
  # 现在：已锁定的直接看记录清单（O(1) 比对，不 fork），只对「没记录」的做一次状态判断；
  # 大小信息整列去掉（界面本来也没用它排序，少一次 du）。
  _lk=$DATA/.splash_status_cache
  [ -f "$LOCKED" ] && cp -f "$LOCKED" "$_lk" 2>/dev/null || : > "$_lk"
  # 预扫已记录目标的 immutable 位：一次 lsattr 批量查，避免循环里逐条 fork
  # （以前 48 条规则逐条 lsattr+stat+du 要 4~8 秒，把应用页所有状态查询都堵住）
  _LA=''   # 换行分隔的「真正 immutable」路径表（mksh 不保证有关联数组）
  _batch=$DATA/.splash_la.$$
  : > "$_batch.paths"
  while read -r _bp _br; do
    [ -n "$_bp" ] || continue
    # 用 target_of 统一算路径（不要在别处再抄一份映射规则：
    # 测试影子目录和将来路径规则变化时，抄一份就会和主逻辑对不上）
    target_of "$_bp" "$_br"
    [ -e "$_st" ] && printf '%s\n' "$_st" >> "$_batch.paths"
  done < "$_lk"
  if [ -s "$_batch.paths" ]; then
    # 只取带 i 标志的行，输出「路径」供上面查表
    lsat_multi "$_batch.paths" > "$_batch.out" 2>/dev/null
    while IFS= read -r _lp; do [ -n "$_lp" ] && _LA="$_LA$_lp
"; done < "$_batch.out"
  fi
  rm -f "$_batch.paths" "$_batch.out"
  rules | while read -r pkg rel; do
    target_of "$pkg" "$rel"
    if [ ! -d "$_sb" ]; then st=未安装
    elif grep -qxF "$pkg $rel" "$_lk" 2>/dev/null; then
      target_of "$pkg" "$rel"
      # 记录里有不等于现在还锁着：chattr 可能被外部解除（用户手解锁、系统清理、
      # App 卸载重装）。这里回读真实属性，失效的显示「未锁」而不是继续报「已锁定」。
      # 性能：lsattr 一次性批量查（下面 _batch 预先算好），不在循环里逐条 fork。
      case "
$_LA" in
        *"
$_st
"*) st=已锁定 ;;
        *) if is_weak "$_st"; then st=已锁定·弱
           elif [ -e "$_st" ]; then st=未锁
           else st=不存在; fi ;;
      esac
    elif skipped "$pkg" "$rel"; then st=已解锁
    elif [ -e "$_st" ]; then st=待锁定
    else st=不存在; fi
    printf '%s|%s|%s|%s\n' "$pkg" "$rel" "$st" 0
  done
  rm -f "$_lk"
}

discover() {   # [包名]：默认只扫规则表里的 App，避免全盘 find 卡住系统
  _re='(splash|launch_?ad|open_?screen_?ad|kaiping|ad_?cache|adcache|tt_?ad|ksad|gdt_?ad|pangle|mintegral|bdad|sigmob)'
  _tmp=$DATA/splash_rules.$$
  rules > "$_tmp" 2>/dev/null
  if [ -n "${1:-}" ]; then _pkgs=$1; else _pkgs=$(awk '{print $1}' "$_tmp" 2>/dev/null | sort -u); fi
  if command -v timeout >/dev/null 2>&1; then _tmo="timeout 12"; else _tmo=; fi
  _out=$DATA/splash_discover.$$
  : > "$_out"
  for pkg in $_pkgs; do
    valid_pkg "$pkg" || continue
    for base in /data/data /data/media/0/Android/data; do
      _d=$base/$pkg
      [ -d "$_d" ] || continue
      $_tmo find "$_d" -mindepth 1 -maxdepth 6 -type d 2>/dev/null |
        grep -iE "/[^/]*${_re}[^/]*$" | head -n 12 |
      while IFS= read -r hit; do
        rel=${hit#"$_d"/}
        [ "$base" = /data/media/0/Android/data ] && rel="@sdcard:$rel"
        valid_rel "$rel" || continue
        awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {f=1} END {exit !f}' "$_tmp" && continue
        kb=$(du -sk "$hit" 2>/dev/null | cut -f1)
        printf '%s|%s|%s\n' "$pkg" "$rel" "${kb:-0}" >> "$_out"
      done
    done
  done
  sort -u "$_out" | head -n 60
  rm -f "$_tmp" "$_out"
}

case "$1" in
  status)
    if capable; then echo chattr=1; else echo chattr=0; fi
    echo rules=$(rules | grep -c .)
    echo locked=$(_c "$LOCKED")
    echo skipped=$(_c "$SKIPF")
    echo applied=$(cat "$DATA/splash_applied" 2>/dev/null || echo never)
    # 老用户兼容：以前是开机无条件锁，没有 splash.enable 标记但已经锁过目录的，算「已开启」，
    # 否则升级后界面显示「未开启/已锁定 N 个」自相矛盾，用户也不知道该不该点关闭
    if [ -f "$DATA/splash.enable" ]; then echo enabled=1
    elif [ -s "$LOCKED" ]; then echo enabled=1; echo legacy=1
    else echo enabled=0; fi
    ;;
  enable)   touch "$DATA/splash.enable"; echo "locked=$(apply)"; date '+%F %T' > "$DATA/splash_applied" ;;
  disable)  rm -f "$DATA/splash.enable"; unlockall; echo ok ;;
  apply)    echo "locked=$(apply "${2:-}")"; date '+%F %T' > "$DATA/splash_applied" ;;
  unlock)   unlock "$2" "${3:-}" ;;
  unlockall) unlockall ;;
  list)     list ;;
  discover) discover "${2:-}" ;;
  add)      # add <包名> <路径>：加到用户规则表
    valid_pkg "$2" && valid_rel "$3" || { echo bad; exit 0; }
    grep -qxF "$2 $3" "$USERR" || echo "$2 $3" >> "$USERR"
    echo ok ;;
  *) echo "usage: splash.sh status|enable|disable|apply [包名]|unlock <包名> [路径]|unlockall|list|discover [包名]|add <包名> <路径>" ;;
esac
