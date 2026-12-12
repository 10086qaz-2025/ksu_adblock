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
mkdir -p "$DATA"; touch "$USERLIST" "$DONE"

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
    /data/user/*/*|/data/user_de/*/*)
      _rest=${_f#/data/user/}; _rest=${_rest#*/}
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
paths() {
  if [ -s "$EXCLUDE" ]; then
    all_paths | $AWK 'NR==FNR{ gsub(/\r/,""); if($0!="" && $0 !~ /^#/) ex[++n]=$0; next }
                     { for(i=1;i<=n;i++) if(index($0,ex[i])>0) next; print }' "$EXCLUDE" -
  else
    all_paths
  fi
}

lock_one() {
  p=$1
  forbidden "$p" && return 1
  [ -e "$p" ] || return 1
  parent=${p%/*}
  [ -d "$parent" ] || return 1
  immutable "$p" && return 0
  if [ -d "$p" ]; then
    # 以前直接 rm -rf 清空 —— 一旦模式误命中（地图瓦片/离线包/X5 内核），
    # 用户数据就被无声抹掉且无法恢复。改为：内容移到模块自己的回收目录（保留 7 天），
    # 锁失败时还能还原；用户想彻底清可以手动删。
    _trash="$DATA/pathlock.trash/$(date +%F)"
    mkdir -p "$_trash" 2>/dev/null
    _bn=$(printf '%s' "$p" | sed 's#^/##; s#/#_#g')
    if [ -n "$(ls -A "$p" 2>/dev/null)" ] && [ -d "$_trash" ]; then
      mkdir -p "$_trash/$_bn" 2>/dev/null
      # 只搬一层，避免大目录深拷贝拖慢；搬不动就放弃（不删）
      mv "$p"/* "$_trash/$_bn/" 2>/dev/null
      mv "$p"/.[!.]* "$_trash/$_bn/" 2>/dev/null
    fi
    # 清理 7 天前的回收
    find "$DATA/pathlock.trash" -maxdepth 1 -type d -mtime +7 -exec rm -rf {} + 2>/dev/null
  elif [ -f "$p" ]; then
    # 文件同理：备份后清空（很多 App 只要求文件存在且为空）
    _trash="$DATA/pathlock.trash/$(date +%F)"
    mkdir -p "$_trash" 2>/dev/null
    _bn=$(printf '%s' "$p" | sed 's#^/##; s#/#_#g')
    [ -s "$p" ] && cp -f "$p" "$_trash/$_bn" 2>/dev/null
    : > "$p"
  fi
  if chat +i "$p"; then return 0; fi
  # 文件系统不支持不可变：退回 chmod 000（和原模块一致）
  chmod 000 "$p" 2>/dev/null
  touch "$DATA/chattr.warn"
  return 0
}

unlock_one() {
  p=$1
  [ -e "$p" ] || return 0
  # 只处理「确实被本模块锁过」的路径：
  #   · 带 immutable 标志，或
  #   · 权限是 000（弱锁）或 400/644/755 这些本模块可能设置过的值
  # 其他权限的普通文件一律不碰，避免卸载时改坏别人的文件。
  _imm=0; immutable "$p" && _imm=1
  _mode=$(stat -c %a "$p" 2>/dev/null)
  # 注意：chmod 000 后 stat 可能返回 "0" 而不是 "000"，两种都要认，否则弱锁永远解不开
  case "$_mode" in 0|00|000|400|0400) _weak=1 ;; *) _weak=0 ;; esac
  [ "$_imm" = 0 ] && [ "$_weak" = 0 ] && return 0
  chat -i "$p" 2>/dev/null
  # 锁的是目录就恢复可进入，是文件就恢复可读；只在确实锁过时才改
  if [ -d "$p" ]; then
    [ "$_weak" = 1 ] && chmod 755 "$p" 2>/dev/null
  else
    [ "$_weak" = 1 ] && chmod 644 "$p" 2>/dev/null
  fi
  return 0
}

apply() {
  n=0; ok=0
  : > "$DONE.tmp"
  paths | while IFS= read -r p; do
    case "$p" in /*) ;; *) continue ;; esac
    if lock_one "$p"; then echo "$p" >> "$DONE.tmp"; fi
  done
  sort -u "$DONE.tmp" > "$DONE" 2>/dev/null; rm -f "$DONE.tmp"
  _n=$(grep -c . "$DONE" 2>/dev/null); echo "locked=${_n:-0}"
}

unlock() {
  if [ -n "${1:-}" ]; then
    unlock_one "$1"
    awk -v p="$1" '$0!=p' "$DONE" > "$DONE.n" 2>/dev/null; cat "$DONE.n" > "$DONE" 2>/dev/null; rm -f "$DONE.n"
  else
    [ -f "$DONE" ] && while IFS= read -r p; do unlock_one "$p"; done < "$DONE"
    # 解锁用完整清单：即使路径已在排除名单里，也能把之前锁上的解开
    all_paths | while IFS= read -r p; do unlock_one "$p"; done
    : > "$DONE"
  fi
  echo ok
}

case "$1" in
  enable)  touch "$EN"; apply ;;
  disable) rm -f "$EN"; unlock ;;
  lockapps)   # lockapps [包名...]：按通配模式锁这些 App 的广告目录；不给参数则读默认清单
    if [ $# -le 1 ]; then
      _list=$MODDIR/rules/pathlock.apps
      _pkgs=$(grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$_list" 2>/dev/null)
    else
      shift
      _pkgs="$*"
    fi
    _n=0
    # 临时文件每轮先清空：以前不清，第二次进这个分支会把上一轮残留的行再 append 一遍，
    # DONE 清单越滚越大，解锁时白遍历一堆重复路径
    rm -f "$DONE.tmp2"
    : > "$DONE.tmp2"
    for _p in $_pkgs; do
      patterns_hit "$_p" | while IFS= read -r _hit; do
        lock_one "$_hit" && echo "$_hit" >> "$DONE.tmp2"
      done
      _n=$((_n+1))
    done
    if [ -s "$DONE.tmp2" ]; then
      cat "$DONE" "$DONE.tmp2" 2>/dev/null | sort -u > "$DONE.n" && cat "$DONE.n" > "$DONE"
    fi
    rm -f "$DONE.tmp2" "$DONE.n"
    _c=$(grep -c . "$DONE" 2>/dev/null); echo "locked=${_c:-0}" ;;
  patterns)
    [ -f "$PATFILE" ] && grep -c . "$PATFILE" || echo 0 ;;
  apply)   apply ;;
  applyall)  # 固定路径 + 逐 App 通配模式一起锁（开机脚本用）
    apply
    # lockapps 是上面的 case 分支不是函数，必须重新进一次本脚本
    sh "$SELF" lockapps ;;
  unlock)  unlock "${2:-}" ;;
  clear)
    : > "$USERLIST"; unlock ;;
  status)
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
