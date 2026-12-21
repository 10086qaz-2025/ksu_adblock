#!/system/bin/sh
# 本地广告路径锁定（规则清单来自「本地广告拦截 v1.1」作者 临渊羡鱼 的 files/ad.txt）
#   有些广告是缓存到本地的，域名拦截拦不住，所以把广告缓存目录/文件锁死。
#   与原模块的区别：
#     · 用 chattr +i（不可变），不是 chmod 000 —— App 既写不进也删不掉，chmod 只挡住写入
#     · 不在开机时全盘 find（原模块的 ad_search.sh 每次开机扫 /data 全盘，很慢）
#     · 没有 10 秒轮询的热更新循环
#     · 过滤掉 /data/adb、/data/local 这类会破坏其他模块的路径
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
LIST=$MODDIR/rules/pathlock.txt
USERLIST=$DATA/pathlock_user.txt
DONE=$DATA/pathlock_done.txt
EN=$DATA/pathlock.enable
PENDING=$DATA/pathlock.pending
LOCK=$DATA/pathlock.lock

case "$1" in
  enable|disable|apply|applyall|bootapply|lockapps|unlock|clear|add)
    [ ! -L "$DATA" ] && mkdir -p "$DATA" || exit 1
    for _pl_file in "$USERLIST" "$DONE" "$EN" "$PENDING"; do
      if [ -L "$_pl_file" ] || { [ -e "$_pl_file" ] && [ ! -f "$_pl_file" ]; }; then
        echo 'pathlock: 状态文件不可信，未执行' >&2; exit 1
      fi
    done
    ;;
esac

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi

chat() { chattr "$@" 2>/dev/null || toybox chattr "$@" 2>/dev/null || { [ -n "$BB" ] && $BB chattr "$@" 2>/dev/null; }; }
lsat() { lsattr -d "$1" 2>/dev/null || toybox lsattr -d "$1" 2>/dev/null || { [ -n "$BB" ] && $BB lsattr -d "$1" 2>/dev/null; }; }

immutable() { _l=$(lsat "$1") || return 1; case "${_l%% *}" in *i*) return 0 ;; esac; return 1; }

# 不许碰的路径：其他模块、临时目录、本模块自己，以及任何 App 的整个数据根目录
forbidden() {
  _f=$1
  case "$_f" in
    /data/adb/*|/data/local/*|/data/dalvik-cache/*|/data/system/*|/data/misc/*) return 0 ;;
    *"/ksu_adblock"*) return 0 ;;
  esac
  # App 数据根目录判断：去掉固定前缀后，剩余部分若「不含斜杠」= 是 <pkg> 本身（根），
  # 清空会删掉整个 App 数据，拒绝。含斜杠才是 App 内子目录，允许。
  case "$_f" in
    /data/data/*)
      _rest=${_f#/data/data/}
      case "$_rest" in */*) : ;; *) return 0 ;; esac ;;
    /data/user/*/*)
      _rest=${_f#/data/user/}; _rest=${_rest#*/}
      case "$_rest" in */*) : ;; *) return 0 ;; esac ;;
    /data/user_de/*/*)
      _rest=${_f#/data/user_de/}; _rest=${_rest#*/}
      case "$_rest" in */*) : ;; *) return 0 ;; esac ;;
    /data/media/*/Android/data/*)
      _rest=${_f#/data/media/}; _rest=${_rest#*/}; _rest=${_rest#Android/data/}
      case "$_rest" in */*) : ;; *) return 0 ;; esac ;;
  esac
  return 1
}

# 通配模式：只在 App 自己的数据目录里找同名目录/文件（来自 ads289 的逐 App 脚本）
# 格式：每行一个 iname 模式，匹配 /data/data/<包名>/ 和 /data/media/0/Android/data/<包名>/ 下的条目
PATFILE=$MODDIR/rules/pathlock.patterns

patterns_hit() {   # <包名> → 输出命中的绝对路径
  [ -f "$PATFILE" ] || return 0
  _pkg=$1
  valid_pkg_local "$_pkg" || return 0
  for _base in /data/data/$_pkg /data/media/0/Android/data/$_pkg; do
    [ -d "$_base" ] || continue
    while IFS= read -r _pat; do
      [ -n "$_pat" ] || continue
      case "$_pat" in \#*) continue ;; esac
      find "$_base" -maxdepth 4 -iname "$_pat" -print 2>/dev/null | head -n 3
    done < "$PATFILE"
  done
}

valid_pkg_local() { case "$1" in ''|*[!A-Za-z0-9._]*) return 1 ;; esac; case "$1" in *.*) return 0 ;; *) return 1 ;; esac; }

# 完整清单（用于解锁/列出，保证之前锁过的旧路径仍能解开）
all_paths() {
  cat "$LIST" "$USERLIST" 2>/dev/null | sed 's/#.*//' \
    | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -vE '^$' | sort -u
}
# 排除名单：用户可编辑 rules/pathlock.exclude.txt，每行一个包名或路径片段，
# 命中的路径「不再锁」（例如夸克网盘，锁它的 files/download 会导致下载失效）。
EXCLUDE=$MODDIR/rules/pathlock.exclude.txt
filter_excluded() {
  if [ -s "$EXCLUDE" ]; then
    $AWK 'NR==FNR{ gsub(/\r/,""); if($0!="" && $0 !~ /^#/) ex[++n]=$0; next }
                      { for(i=1;i<=n;i++) if(index($0,ex[i])>0) next; print }' "$EXCLUDE" -
  else
    cat
  fi
}
paths() { all_paths | filter_excluded; }

# 只接受 Android 数据根的系统别名；应用内部的符号链接一律拒绝。
safe_path() {
  case "$1" in
    /data/data/*/*) _base=/data/data; _tail=${1#/data/data/} ;;
    /data/user/*/*/*)
      _rem=${1#/data/user/}; _user=${_rem%%/*}; _tail=${_rem#*/}
      case "$_user" in ''|*[!0-9]*) return 1 ;; esac
      _base=/data/user/$_user ;;
    /data/user_de/*/*/*)
      _rem=${1#/data/user_de/}; _user=${_rem%%/*}; _tail=${_rem#*/}
      case "$_user" in ''|*[!0-9]*) return 1 ;; esac
      _base=/data/user_de/$_user ;;
    /data/media/*/Android/data/*/*)
      _rem=${1#/data/media/}; _user=${_rem%%/*}
      case "$_user" in ''|*[!0-9]*) return 1 ;; esac
      _base=/data/media/$_user/Android/data; _tail=${1#"$_base"/} ;;
    *) return 1 ;;
  esac
  valid_pkg_local "${_tail%%/*}" || return 1
  forbidden "$1" && return 1
  _realbase=$(readlink -f "$_base" 2>/dev/null) || return 1
  _resolved=$(readlink -f "$1" 2>/dev/null) || return 1
  [ "$_resolved" = "$_realbase/$_tail" ] || return 1
  [ ! -L "$1" ] || return 1
  forbidden "$_resolved" && return 1
  return 0
}

lock_one() {
  p=$1
  safe_path "$p" || return 1
  [ -e "$p" ] || return 1
  if [ -d "$p" ]; then
    _entries=$(ls -A "$p" 2>/dev/null) || { echo "跳过无法读取的目录: $p" >&2; return 1; }
    [ -z "$_entries" ] || { echo "跳过非空路径（未删除内容）: $p" >&2; return 1; }
  elif [ -f "$p" ]; then
    [ ! -s "$p" ] || { echo "跳过非空路径（未删除内容）: $p" >&2; return 1; }
  else
    return 1
  fi
  # No mutation has happened. An unsupported filesystem must not stop the
  # scan before eligible paths on another filesystem can be processed.
  _attrs=$(lsat "$p") || { echo "无法读取属性，已跳过: $p" >&2; return 3; }
  case "${_attrs%% *}" in ''|*[!a-zA-Z-]*) return 3 ;; *i*) return 1 ;; esac
  # 在任何属性更改之前持久保存意图；异常退出时绝不推测锁的归属。
  (umask 077; set -C; printf '%s\n' "$p" > "$PENDING") || { echo "pending 写入失败: $p" >&2; return 2; }
  if ! chat +i "$p"; then
    touch "$DATA/chattr.warn"
    echo "锁定结果不确定，保留 pending: $p" >&2
    return 2
  fi
  if cp "$DONE" "$LOCK/done-copy" && printf '%s\n' "$p" >> "$LOCK/done-copy" &&
     sort -u "$LOCK/done-copy" > "$LOCK/done-new" && mv -fT "$LOCK/done-new" "$DONE"; then
    rm -f "$PENDING" || { echo "无法移除 pending: $p" >&2; return 2; }
    return 0
  fi
  echo "登记失败，尝试撤销本次锁定: $p" >&2
  # 仅当前进程成功执行 +i 后可以尝试回滚，不对遗留 pending 自动解锁。
  if safe_path "$p" && chat -i "$p"; then
    rm -f "$PENDING" || return 2
  else
    echo "撤销失败，保留 pending: $p" >&2
  fi
  return 2
}

unlock_one() {
  p=$1
  grep -qxF -- "$p" "$DONE" 2>/dev/null || return 1
  if [ -e "$PENDING" ]; then
    # 未能确认 pending 内容时不推测；同一路径只能人工核查。
    [ -s "$PENDING" ] || return 1
    grep -qxF -- "$p" "$PENDING" 2>/dev/null && return 1
  fi
  # 已经不存在且不是悬空链接：只移除登记，不再修改任何对象。
  [ -e "$p" ] || { [ -L "$p" ] && return 1; return 0; }
  safe_path "$p" || return 1
  # 只处理「确实被本模块锁过」的路径：
  #   · 带 immutable 标志，或
  #   · 权限是 000（弱锁）或 400/644/755 这些本模块可能设置过的值
  # 其他权限的普通文件一律不碰，避免卸载时改坏别人的文件。
  _attrs=$(lsat "$p") || { echo "无法读取属性，保留记录: $p" >&2; return 1; }
  _imm=0; case "${_attrs%% *}" in *i*) _imm=1 ;; esac
  _mode=$(stat -c %a "$p" 2>/dev/null)
  # 注意：chmod 000 后 stat 可能返回 "0" 而不是 "000"，两种都要认，否则弱锁永远解不开
  case "$_mode" in 0|00|000|400|0400) _weak=1 ;; *) _weak=0 ;; esac
  [ "$_imm" = 0 ] && [ "$_weak" = 0 ] && return 0
  if [ "$_imm" = 1 ]; then chat -i "$p" 2>/dev/null || return 1; fi
  # 锁的是目录就恢复可进入，是文件就恢复可读；只在确实锁过时才改
  if [ -d "$p" ]; then
    [ "$_weak" = 1 ] && { chmod 755 "$p" 2>/dev/null || return 1; }
  else
    [ "$_weak" = 1 ] && { chmod 644 "$p" 2>/dev/null || return 1; }
  fi
  return 0
}

apply() {
  paths > "$LOCK/paths" || return 1
  while IFS= read -r p; do
    case "$p" in /*) ;; *) continue ;; esac
    lock_one "$p"; _rc=$?
    [ "$_rc" -ne 2 ] || return 1
    [ "$_rc" != 3 ] || _pl_unreadable=$((_pl_unreadable+1))
  done < "$LOCK/paths"
}

lockapps() {
  if [ $# -eq 0 ]; then
    _pkgs=$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODDIR/rules/pathlock.apps" 2>/dev/null)
  else
    _pkgs="$*"
  fi
  for _p in $_pkgs; do
    _raw_hits=$LOCK/hits.raw
    patterns_hit "$_p" > "$_raw_hits" || { rm -f "$_raw_hits"; return 1; }
    filter_excluded < "$_raw_hits" > "$LOCK/hits" || { rm -f "$_raw_hits"; return 1; }
    rm -f "$_raw_hits"
    while IFS= read -r _hit; do
      lock_one "$_hit"; _rc=$?
      [ "$_rc" -ne 2 ] || return 1
      [ "$_rc" != 3 ] || _pl_unreadable=$((_pl_unreadable+1))
    done < "$LOCK/hits"
  done
  return 0
}

_pl_unreadable=0
lock_result() {
  _pl_count=$(grep -c . "$DONE" 2>/dev/null); _pl_rc=$?
  [ "$_pl_rc" -le 1 ] || return 1
  printf 'locked=%s\nattributes_unavailable=%s\n' "$_pl_count" "$_pl_unreadable"
  [ "$_pl_unreadable" = 0 ] || return 3
}

unlock() {
  # 只解登记清单，失败的条目保留以便重试。
  : > "$LOCK/done-new" || return 1
  _failed=0
  while IFS= read -r _entry; do
    [ -n "$_entry" ] || continue
    if [ -n "${1:-}" ] && [ "$_entry" != "$1" ]; then
      printf '%s\n' "$_entry" >> "$LOCK/done-new" || return 1
    elif ! unlock_one "$_entry"; then
      printf '%s\n' "$_entry" >> "$LOCK/done-new" || return 1
      _failed=$((_failed+1))
    fi
  done < "$DONE"
  mv -fT "$LOCK/done-new" "$DONE" || return 1
  if [ "$_failed" -gt 0 ]; then
    echo "unlock-failed=$_failed"
    return 1
  fi
  echo ok
}

# 所有修改状态的命令共享互斥；中断留下的锁目录须人工核实后移除。
case "$1" in
  enable|disable|apply|applyall|bootapply|lockapps|unlock|clear|add)
    mkdir "$LOCK" 2>/dev/null || { echo "pathlock 正在运行或锁目录遗留: $LOCK" >&2; exit 1; }
    trap 'rm -f "$LOCK/paths" "$LOCK/hits" "$LOCK/hits.raw" "$LOCK/done-copy" "$LOCK/done-new"; rmdir "$LOCK" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
    for _pl_file in "$USERLIST" "$DONE"; do
      if [ ! -e "$_pl_file" ]; then (umask 077; set -C; : > "$_pl_file") || exit 1; fi
    done
    if [ -e "$PENDING" ]; then
      case "$1" in
        disable|unlock|clear) : ;; # 允许处理其他已登记的路径，pending 本身绝不自动解锁。
        *) echo "存在待人工核查的 pending，禁止新增锁定: $PENDING" >&2; exit 1 ;;
      esac
    fi ;;
esac

case "$1" in
  enable)
    if [ ! -e "$EN" ]; then (umask 077; set -C; : > "$EN") || exit 1; fi
    apply && lockapps && lock_result ;;
  disable) unlock && { [ ! -e "$PENDING" ] || { echo "pending 需人工核查"; exit 1; }; rm -f "$EN"; } ;;
  lockapps)   # lockapps [包名...]：按通配模式锁这些 App 的广告目录；不给参数则读默认清单
    shift; lockapps "$@" && lock_result ;;
  patterns)
    [ -f "$PATFILE" ] && grep -c . "$PATFILE" || echo 0 ;;
  apply)   apply && lock_result ;;
  applyall)  # 固定路径 + 逐 App 通配模式一起锁（开机脚本用）
    apply && lockapps && lock_result ;;
  bootapply) # 与 disable/unlock 互斥后重新检查开关，避免延时任务重锁
    [ -f "$EN" ] || exit 0
    apply && lockapps && lock_result ;;
  unlock)  unlock "${2:-}" ;;
  clear)
    unlock && { [ ! -e "$PENDING" ] || { echo "pending 需人工核查"; exit 1; }; : > "$USERLIST"; } ;;
  status)
    if [ -e "$PENDING" ]; then echo pending=1; else echo pending=0; fi
    if [ -f "$EN" ]; then echo enabled=1; else echo enabled=0; fi
    echo total=$(paths | grep -c .)
    _n=$(grep -c . "$DONE" 2>/dev/null); echo locked=${_n:-0}
    # 以前这里对 3558 条路径逐条做 [ -e ]，手机上要 3~6 秒；而管理器执行界面的命令是
    # 一条跑完才跑下一条 —— 应用页打开时这一条就把后面所有状态查询全堵住，看起来就是「卡死」。
    # 现在不遍历全表：只数记录里真实存在的（通常几十条），数量级从 3558 降到几十。
    _ex=0
    if [ -f "$DONE" ]; then
      _ex=$(while IFS= read -r p; do [ -e "$p" ] && echo x; done < "$DONE" | grep -c .)
    fi
    echo existing=${_ex:-0}
    ;;
  list)
    lim=${2:-30}
    paths | head -n "$lim" | while IFS= read -r p; do
      if [ ! -e "$p" ]; then st=不存在
      elif immutable "$p"; then st=已锁定
      elif [ "$(stat -c %a "$p" 2>/dev/null)" = 000 ]; then st=已锁定·弱
      else st=未锁; fi
      printf '%s|%s\n' "$p" "$st"
    done ;;
  add)
    case "${2:-}" in /*) ;; *) echo bad; exit 0 ;; esac
    grep -qxF "$2" "$USERLIST" || echo "$2" >> "$USERLIST"
    echo ok ;;
  *) echo "usage: pathlock.sh enable|disable|apply|applyall|lockapps <包名...>|patterns|unlock [路径]|clear|status|list [N]|add <路径>" ;;
esac
