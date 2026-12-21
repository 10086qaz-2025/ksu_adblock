#!/system/bin/sh
# 开屏广告缓存锁定 —— 移植自 XGuard v0.8.7（作者 Xuan）features/shield/lib.sh 的 splash_* 部分。
# 规则表来自 liuzq2002/Adguard-Home-For-Magisk-Mod 的 scripts/NoAdsService.sh（commit 0a0717ba）。
# 仅对空目录、空文件或新建空占位文件设不可变；绝不清空或搬移已有内容。
#   @sdcard: 前缀走真实路径 /data/media/0（/sdcard 是 FUSE，chattr 无效）。
#   目标上级目录不存在则失败，不会以 root 身份乱建目录。
#   锁住后 App 若需要重装/更新该目录，用 unlock 解锁。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
RULES=$MODDIR/rules/splash.rules
USERR=$DATA/splash_user.rules
SKIPF=$DATA/splash_skip.txt
LOCKED=$DATA/splash_locked.list
[ ! -L "$DATA" ] && mkdir -p "$DATA" || exit 1
for _state_file in "$USERR" "$SKIPF" "$LOCKED"; do
  [ ! -L "$_state_file" ] && { [ ! -e "$_state_file" ] || [ -f "$_state_file" ]; } || exit 1
  if [ ! -e "$_state_file" ]; then (umask 077; set -C; : > "$_state_file") 2>/dev/null || exit 1; fi
done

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
  # 每次只使用自己创建的私有目录，不截断或删除历史同名文件。
  _probe_dir=$(umask 077; mktemp -d "$DATA/.chattr-probe.XXXXXXXXXX") || return 1
  _probe=$_probe_dir/probe
  (umask 077; set -C; : > "$_probe") 2>/dev/null || { rmdir "$_probe_dir" 2>/dev/null; return 1; }
  if chat +i "$_probe" 2>/dev/null; then
    # 无法解除时保留探针，不删除不明状态的文件。
    chat -i "$_probe" 2>/dev/null || return 1
    rm -f "$_probe" && rmdir "$_probe_dir" || return 1
    return 0
  fi
  rm -f "$_probe"
  rmdir "$_probe_dir" 2>/dev/null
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

# 记录格式：旧版 pkg rel；新版 pkg rel S|W 设备号:inode。
# 旧记录只能证明曾登记，不能证明当前 inode 的归属：仅允许解除 immutable，
# 不删除旧式弱锁文件。新版写前登记，崩溃后可重试；不自动清除事务锁。
valid_pkg() {
  case "$1" in ''|.*|*.|*..*|*[!A-Za-z0-9._]*) return 1 ;; *.*) return 0 ;; *) return 1 ;; esac
}
valid_rel() {
  _vr=$1; case "$_vr" in @sdcard:*) _vr=${_vr#@sdcard:} ;; esac
  case "$_vr" in ''|/*|*/|*//*|.|..|./*|../*|*/./*|*/../*|*/.|*/..|*[!A-Za-z0-9._/-]*) return 1 ;; esac
  return 0
}
target_of() {
  case "$2" in
    @sdcard:*) _sb=/data/media/0/Android/data/$1; _st=$_sb/${2#@sdcard:} ;;
    *) _sb=/data/data/$1; _st=$_sb/$2 ;;
  esac
}
immutable() {
  _la=$(lsat "$1") || return 1
  case "${_la%% *}" in *i*) return 0 ;; esac
  return 1
}
# Unlike immutable(), this must distinguish an explicit attribute reading from
# a failed or malformed lsattr response before discarding a recovery record.
not_immutable() {
  _la=$(lsat "$1") || return 1
  read -r _flags _attr_path <<EOF
$_la
EOF
  case "$_flags" in ????????* ) ;; *) return 1 ;; esac
  case "$_flags" in *[!a-zA-Z-]*|*i*) return 1 ;; esac
  [ "$_attr_path" = "$1" ]
}
is_weak() { [ -f "$1" ] && [ ! -L "$1" ] && [ ! -s "$1" ] && [ "$(stat -c %a "$1" 2>/dev/null)" = 400 ]; }
identity() { stat -c '%d:%i' "$1" 2>/dev/null; }
# /data/data 本身是 Android 正常系统别名；包目录及其后所有分量禁止符号链接。
safe_target() {
  [ -d "$_sb" ] && [ ! -L "$_sb" ] || return 1
  _walk=$_sb; _rest=${_st#"$_sb"/}
  while [ -n "$_rest" ]; do
    _part=${_rest%%/*}; _walk=$_walk/$_part
    case "$_rest" in */*) _rest=${_rest#*/} ;; *) _rest= ;; esac
    [ ! -L "$_walk" ] || return 1
    [ -z "$_rest" ] || [ -d "$_walk" ] || return 1
  done
  _base_real=$(readlink -f "$_sb") || return 1
  _parent_real=$(readlink -f "${_st%/*}") || return 1
  case "$_parent_real/" in "$_base_real/"*) return 0 ;; *) return 1 ;; esac
}
# Permit an absent target only after checking every existing component.  In
# particular, -e alone treats dangling symlinks as absent.
safe_missing() {
  _walk=$_sb; _rest=${_st#"$_sb"/}; _missing=0
  while :; do
    [ ! -L "$_walk" ] || return 1
    if [ -e "$_walk" ]; then
      [ "$_missing" = 0 ] || return 1
      [ -z "$_rest" ] || [ -d "$_walk" ] || return 1
    else
      _missing=1
    fi
    [ -n "$_rest" ] || break
    _part=${_rest%%/*}; _walk=$_walk/$_part
    case "$_rest" in */*) _rest=${_rest#*/} ;; *) _rest= ;; esac
  done
  [ "$_missing" = 1 ]
}
record_add() {
  cp "$LOCKED" "$LOCKED.tmp.$$" && printf '%s %s %s %s\n' "$1" "$2" "$3" "$4" >> "$LOCKED.tmp.$$" && mv -f "$LOCKED.tmp.$$" "$LOCKED"
}
record_remove() {
  awk -v p="$1" -v r="$2" '!($1==p && $2==r)' "$LOCKED" > "$LOCKED.tmp.$$" && mv -f "$LOCKED.tmp.$$" "$LOCKED"
}
# Keep the creation descriptor open through ownership setup and cleanup, so an
# unlinked inode cannot be reused and mistaken for our placeholder.
create_owned() (
  _owner=$(stat -c '%u:%g' "${_st%/*}" 2>/dev/null) || return 1
  case "$_owner" in *[!0-9:]*|:*|*:|'') return 1 ;; *:*) ;; *) return 1 ;; esac
  set -C
  exec 9> "$_st" || return 1
  set +C
  _created=$(stat -Lc '%d:%i' /proc/self/fd/9 2>/dev/null) || return 1
  if chown "$_owner" /proc/self/fd/9 2>/dev/null &&
     [ "$(stat -Lc '%u:%g' /proc/self/fd/9 2>/dev/null)" = "$_owner" ] &&
     [ ! -L "$_st" ] && [ "$(identity "$_st")" = "$_created" ]; then
    printf '%s\n' "$_created"
    return 0
  fi
  # Never clean up a replacement or any object with an existing record.
  if [ ! -L "$_st" ] && [ -f "$_st" ] && [ ! -s "$_st" ] &&
     [ "$(identity "$_st")" = "$_created" ] &&
     ! awk -v p="$1" -v r="$2" '$1==p && $2==r {f=1} END {exit !f}' "$LOCKED"; then
    rm -f "$_st" 2>/dev/null
  fi
  return 1
)
lock_one() { # pkg rel; no destructive clearing or adoption of existing locks
  target_of "$1" "$2"; safe_target || return 1
  _new=0
  if [ -e "$_st" ]; then
    immutable "$_st" && return 1
    is_weak "$_st" && return 1
    if [ -d "$_st" ]; then
      _contents=$(ls -A "$_st" 2>/dev/null) || return 1
      [ -z "$_contents" ] || return 1
    elif [ -f "$_st" ]; then [ ! -s "$_st" ] || return 1
    else return 1; fi
  else
    # noclobber plus an open descriptor prevents adopting a replacement.
    _id=$(create_owned "$1" "$2") || return 1
    _new=1
  fi
  if [ "$_new" = 0 ]; then _id=$(identity "$_st") || return 1; fi
  [ ! -L "$_st" ] && [ "$(identity "$_st")" = "$_id" ] || return 1
  record_add "$1" "$2" S "$_id" || return 1
  chat +i "$_st" && return 0
  # A weak placeholder is only safe for a file we just created ourselves.
  [ "$_new" = 1 ] || return 1
  awk -v p="$1" -v r="$2" -v id="$_id" '{if ($1==p && $2==r) print p, r, "W", id; else print}' "$LOCKED" > "$LOCKED.tmp.$$" && mv -f "$LOCKED.tmp.$$" "$LOCKED" || return 1
  chmod 0400 "$_st" || return 1
  touch "$DATA/chattr.warn" || return 1
  return 0
}
unlock_one() { # pkg rel type identity
  target_of "$1" "$2"
  if [ ! -e "$_st" ]; then safe_missing; return $?; fi
  safe_target || return 1
  if [ -n "$3" ]; then
    case "$3" in S|W) ;; *) return 1 ;; esac
    [ -n "$4" ] && [ "$(identity "$_st")" = "$4" ] || return 1
  fi
  if [ "$3" = W ]; then
    is_weak "$_st" || return 1
    rm -f "$_st" || return 1
  elif immutable "$_st"; then
    chat -i "$_st" || return 1
    not_immutable "$_st" || return 1
    [ -z "$3" ] || { [ ! -L "$_st" ] && [ "$(identity "$_st")" = "$4" ]; } || return 1
  elif [ "$3" = S ] && not_immutable "$_st" &&
       [ ! -L "$_st" ] && [ "$(identity "$_st")" = "$4" ]; then
    # A strong-lock transaction may have stopped before +i or after -i.
    return 0
  else
    # Pending/legacy weak locks cannot safely be attributed or removed.
    return 1
  fi
  return 0
}

rules() {   # 输出「包名 路径」，内置 + 用户自定义，去重
  cat "$RULES" "$USERR" 2>/dev/null | sed 's/#.*//' | awk 'NF>=2 {p=$1; r=$2; k=p" "r; if(!(k in s)){s[k]=1; print p, r}}'
}

skipped() {   # <pkg> <rel>
  [ -s "$SKIPF" ] || return 1
  awk -v p="$1" -v r="$2" '$1==p && ($2==r || NF==1) {f=1} END {exit !f}' "$SKIPF"
}

apply() {
  _input=$DATA/.splash_rules.$$
  rules > "$_input" || return 1
  _failed=0
  while read -r pkg rel; do
    [ -n "${1:-}" ] && [ "$pkg" != "$1" ] && continue
    valid_pkg "$pkg" && valid_rel "$rel" || { _failed=1; continue; }
    skipped "$pkg" "$rel" && continue
    if awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {f=1} END {exit !f}' "$LOCKED"; then
      _kind=$(awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {print $3; exit}' "$LOCKED")
      _rid=$(awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {print $4; exit}' "$LOCKED")
      target_of "$pkg" "$rel"
      if ! safe_target; then _failed=1
      elif [ -z "$_kind" ]; then immutable "$_st" || _failed=1
      elif [ -z "$_rid" ] || [ "$(identity "$_st")" != "$_rid" ]; then _failed=1
      elif [ "$_kind" = S ]; then
        if immutable "$_st"; then :
        elif not_immutable "$_st" && [ ! -L "$_st" ] &&
             [ "$(identity "$_st")" = "$_rid" ]; then
          record_remove "$pkg" "$rel" && lock_one "$pkg" "$rel" || _failed=1
        else _failed=1; fi
      elif [ "$_kind" = W ]; then is_weak "$_st" || _failed=1
      else _failed=1; fi
      continue
    fi
    target_of "$pkg" "$rel"
    [ -d "$_sb" ] || continue
    lock_one "$pkg" "$rel" || _failed=1
  done < "$_input"
  rm -f "$_input"
  printf 'locked=%s\n' "$(_c "$LOCKED")"
  [ "$_failed" = 0 ]
}
unlock_selected() {
  _select_pkg=$1; _select_rel=$2; _failed=0
  _input=$DATA/.splash_unlock.$$
  cp "$LOCKED" "$_input" || return 1
  while read -r pkg rel kind ident extra; do
    [ -n "$pkg" ] || continue
    [ -n "$_select_pkg" ] && [ "$pkg" != "$_select_pkg" ] && continue
    [ -n "$_select_rel" ] && [ "$rel" != "$_select_rel" ] && continue
    if ! valid_pkg "$pkg" || ! valid_rel "$rel" || [ -n "$extra" ]; then _failed=1; continue; fi
    if unlock_one "$pkg" "$rel" "$kind" "$ident"; then
      record_remove "$pkg" "$rel" || _failed=1
    else _failed=1; fi
  done < "$_input"
  rm -f "$_input"
  [ "$_failed" = 0 ]
}
unlock() {
  valid_pkg "$1" && { [ -z "$2" ] || valid_rel "$2"; } || { echo bad; return 1; }
  if [ -n "$2" ]; then _skip="$1 $2"; else _skip=$1; fi
  grep -qxF "$_skip" "$SKIPF" || printf '%s\n' "$_skip" >> "$SKIPF" || return 1
  unlock_selected "$1" "$2" || return 1
  echo ok
}
# 只能在持有 .splash.lock 时调用：旧记录不能证明对象归属。
unlock_owned() {
  valid_pkg "$1" && valid_rel "$2" || { echo bad; return 1; }
  awk -v p="$1" -v r="$2" '
    $1 == p && $2 == r {
      n++
      if (NF != 4 || ($3 != "S" && $3 != "W") || $4 !~ /^[0-9]+:[0-9]+$/) bad=1
    }
    END { if (n != 1 || bad) exit 1 }
  ' "$LOCKED" || { echo '登记缺失、重复或归属不明，保留记录' >&2; return 1; }
  unlock "$1" "$2"
}
unlockall() { unlock_selected '' '' || return 1; echo ok; }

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
  while read -r _bp _br _bk _bi _bx; do
    [ -n "$_bp" ] || continue
    # 用 target_of 统一算路径（不要在别处再抄一份映射规则：
    # 测试影子目录和将来路径规则变化时，抄一份就会和主逻辑对不上）
    target_of "$_bp" "$_br"
    [ -z "$_bx" ] && safe_target && [ -e "$_st" ] &&
      { [ -z "$_bk" ] || { [ "$_bk" = S ] && [ -n "$_bi" ] && [ "$(identity "$_st")" = "$_bi" ]; }; } &&
      printf '%s\n' "$_st" >> "$_batch.paths"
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
    elif awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {f=1} END {exit !f}' "$_lk"; then
      target_of "$pkg" "$rel"
      # 记录里有不等于现在还锁着：chattr 可能被外部解除（用户手解锁、系统清理、
      # App 卸载重装）。这里回读真实属性，失效的显示「未锁」而不是继续报「已锁定」。
      # 性能：lsattr 一次性批量查（下面 _batch 预先算好），不在循环里逐条 fork。
      case "
$_LA" in
        *"
$_st
"*) st=已锁定 ;;
        *) _kind=$(awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {print $3; exit}' "$_lk")
           _rid=$(awk -v p="$pkg" -v r="$rel" '$1==p && $2==r {print $4; exit}' "$_lk")
           if [ "$_kind" = W ] && [ -n "$_rid" ] && safe_target && [ "$(identity "$_st")" = "$_rid" ] && is_weak "$_st"; then st=已锁定·弱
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
  enable|disable|apply|bootapply|unlock|unlock-owned|unlockall|add)
    if ! mkdir "$DATA/.splash.lock" 2>/dev/null; then echo 'splash busy or stale lock' >&2; exit 1; fi
    trap 'rmdir "$DATA/.splash.lock" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
    ;;
esac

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
  enable)   touch "$DATA/splash.enable" || exit 1; apply || exit 1; date '+%F %T' > "$DATA/splash_applied" ;;
  disable)  unlockall || exit 1; rm -f "$DATA/splash.enable" || exit 1 ;;
  apply)    apply "${2:-}" || exit 1; date '+%F %T' > "$DATA/splash_applied" ;;
  bootapply) # 在互斥锁内复核开关；手动 apply 仍不依赖开关
    [ -f "$DATA/splash.enable" ] && [ ! -f "$DATA/disabled" ] || exit 0
    apply || exit 1; date '+%F %T' > "$DATA/splash_applied" ;;
  unlock)   unlock "$2" "${3:-}" ;;
  unlock-owned) [ "$#" -eq 3 ] && unlock_owned "$2" "$3" ;;
  unlockall) unlockall ;;
  list)     list ;;
  discover) discover "${2:-}" ;;
  add)      # add <包名> <路径>：加到用户规则表
    valid_pkg "$2" && valid_rel "$3" || { echo bad; exit 1; }
    grep -qxF "$2 $3" "$USERR" || echo "$2 $3" >> "$USERR"
    echo ok ;;
  *) echo "usage: splash.sh status|enable|disable|apply [包名]|unlock <包名> [路径]|unlockall|list|discover [包名]|add <包名> <路径>" ;;
esac
