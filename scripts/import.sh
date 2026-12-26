#!/system/bin/sh
# 从本机其他去广告模块的目录里抽取 hosts 规则，合并进本模块。
# 用途：ads 289 这类「规则写死在 zip 里、没有远程地址」的模块没法自动更新，
#       但只要它还装着，就能把它的 hosts 抽出来合并（每次抽都是它当前版本的规则）。
# 抽取结果写到 $DATA/local/imported.txt，build() 会自动合并（在 /sdcard/AdBlock/*.txt 之后）。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
MODS=${MODULES_DIR:-/data/adb/modules}
MYID=$(grep -m1 '^id=' "$MODDIR/module.prop" 2>/dev/null | cut -d= -f2)
MYID=${MYID:-ksu_adblock}
OUT=$DATA/local/imported.txt
XGUARD_HOSTS=/data/adb/xguard/shield/hosts
[ ! -L "$DATA" ] && [ ! -L "$DATA/local" ] && mkdir -p "$DATA/local" || exit 1

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi

# 从 hosts 文本里取域名（兼容「IP 域名」「纯域名」「0.0.0.0 域名」三种写法）
extract() {
  $AWK '
    {
      gsub(/\r/,""); sub(/#.*/,"")
      if (NF == 0) next
      if (NF >= 2 && $1 ~ /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::)$/) d = $2
      else if (NF == 1) d = $1
      else next
      d = tolower(d)
      if (d ~ /^(localhost|localhost\.localdomain|local|broadcasthost|ip6-.*)$/) next
      if (d !~ /^[a-z0-9_.-]+\.[a-z0-9-]+$/) next
      print d
    }'
}

scan() (   # 列出候选来源（不写入）；同一模块多个 hosts 合并成一行
  _scanraw=$(mktemp "$DATA/local/.import-scan-raw.XXXXXX") || exit 1
  _scansorted=$(mktemp "$DATA/local/.import-scan-sorted.XXXXXX") || { rm -f "$_scanraw"; exit 1; }
  trap 'rm -f "$_scanraw" "$_scansorted"' EXIT
  scan_count() {
    extract < "$1" > "$_scanraw" || return 1
    sort -u "$_scanraw" > "$_scansorted" || return 1
    wc -l < "$_scansorted"
  }
  for m in "$MODS"/*; do
    [ -d "$m" ] || continue
    id=${m##*/}
    case "$id" in ''|*[!A-Za-z0-9._-]*) continue ;; esac
    if [ "$id" = "$MYID" ] || [ "$id" = "ksu_adblock" ]; then continue; fi
    case "$m" in *ksu_adblock*) continue ;; esac
    _mid=$(grep -m1 '^id=' "$m/module.prop" 2>/dev/null | cut -d= -f2)
    if [ "$_mid" = "$MYID" ]; then continue; fi
    _files=""; _n=0
    for f in "$m/hosts" "$m/system/etc/hosts" "$m/Host/all" "$m/system/etc/hosts.txt"; do
      [ -f "$f" ] || continue
      _files="$_files $f"
      _k=$(scan_count "$f") || { echo '扫描来源失败' >&2; exit 1; }
      _n=$((_n + ${_k:-0}))
    done
    [ -n "$_files" ] && [ "$_n" -ge 10 ] || continue
    name=$(grep -m1 '^name=' "$m/module.prop" 2>/dev/null | cut -d= -f2- | tr '|\r' '  ')
    printf '%s|%s|%s|%s\n' "$id" "${name:-$id}" "$_n" "$(echo $_files | cut -d' ' -f1)"
  done
  # XGuard 运行时的合并结果。只有 XGuard 模块仍安装（或禁用）时才列为来源；
  # 已卸载后残留的 /data/adb/xguard/ 数据无法更新、导入无意义，
  # 之前每次都列出「残留规则」让用户误以为删不掉，现在直接跳过。
  _xg_mod=""
  for d in "$MODS"/xguard "$MODS"/*xguard*; do [ -d "$d" ] && _xg_mod=$d && break; done
  if [ -n "$_xg_mod" ]; then
    for f in "$XGUARD_HOSTS"; do
      [ -f "$f" ] || continue
      n=$(scan_count "$f") || { echo '扫描来源失败' >&2; exit 1; }
      [ "${n:-0}" -ge 10 ] || continue
      printf '%s|%s|%s|%s\n' "xguard:runtime" "XGuard 运行时规则" "$n" "$f"
    done
  fi
)

apply() (
  _select_mode=$1; shift
  _selection=' '; _remaining=0
  if [ "$_select_mode" = selected ]; then
    [ "$#" -gt 0 ] && [ "$#" -le 50 ] || exit 2
    for _id in "$@"; do
      case "$_id" in xguard:runtime) ;; ''|*[!A-Za-z0-9._-]*) exit 2 ;; esac
      case "$_selection" in *" $_id "*) exit 2 ;; esac
      _selection="$_selection$_id "; _remaining=$((_remaining+1))
    done
  fi
  # 临时文件与目标同目录，以便校验完成后原子替换；失败时绝不动旧文件。
  _raw=$(mktemp "$DATA/local/.import-raw.XXXXXX") || exit 1
  _list=$(mktemp "$DATA/local/.import-list.XXXXXX") || { rm -f "$_raw"; exit 1; }
  _sorted=$(mktemp "$DATA/local/.import-sorted.XXXXXX") || { rm -f "$_raw" "$_list"; exit 1; }
  _one=$(mktemp "$DATA/local/.import-one.XXXXXX") || { rm -f "$_raw" "$_list" "$_sorted"; exit 1; }
  _one_sorted=$(mktemp "$DATA/local/.import-one-sorted.XXXXXX") || { rm -f "$_raw" "$_list" "$_sorted" "$_one"; exit 1; }
  trap 'rm -f "$_raw" "$_list" "$_sorted" "$_one" "$_one_sorted"' EXIT
  import_file() {
    extract < "$1" > "$_one" && sort -u "$_one" > "$_one_sorted" || return 1
    _count=$(wc -l < "$_one_sorted") || return 1
    case "$_count" in ''|*[!0-9\ ]*) return 1 ;; esac
    _actual=$((_actual + _count))
    cat "$_one_sorted" >> "$_raw"
  }
  scan > "$_list" || { echo '扫描来源失败' >&2; exit 1; }
  [ -s "$_list" ] || { echo '没有可导入来源，保留原有规则' >&2; exit 1; }
  while IFS='|' read -r id name n f; do
    if [ "$_select_mode" = selected ]; then
      case "$_selection" in *" $id "*) _remaining=$((_remaining-1)) ;; *) continue ;; esac
    fi
    case "$n" in *[!0-9\ ]*|'') echo '来源计数无效' >&2; exit 1 ;; esac
    [ -n "$id" ] && [ "$n" -ge 10 ] || { echo '来源无效' >&2; exit 1; }
    echo "导入 $name（$n 条）" >&2
    # 关键：先抽扫描结果里给出的真实路径 $f。
    # 以前只用 "$MODS/$id/..." 拼路径，XGuard 的规则在 /data/adb/xguard/ 下，
    # 拼出来的路径根本不存在 → 扫描说有几千条，导入却是 0 条（用户反馈"真的有效吗"）
    [ -n "$f" ] && [ -f "$f" ] || { echo '来源已不存在' >&2; exit 1; }
    _actual=0
    import_file "$f" || { echo '读取来源失败' >&2; exit 1; }
    # XGuard 运行时文件是单独来源，扫描计数未包含同名模块目录，不能重复叠加。
    if [ "$f" != "$XGUARD_HOSTS" ]; then
      for g in "$MODS/$id/hosts" "$MODS/$id/system/etc/hosts" "$MODS/$id/Host/all" "$MODS/$id/system/etc/hosts.txt"; do
        [ -f "$g" ] || continue
        [ "$g" = "$f" ] && continue
        import_file "$g" || { echo '读取来源失败' >&2; exit 1; }
      done
    fi
    [ "$_actual" -eq "$n" ] || { echo '来源在扫描后发生变化，保留原有规则' >&2; exit 1; }
  done < "$_list"
  [ "$_remaining" -eq 0 ] || { echo '所选来源已不存在，保留原有规则' >&2; exit 1; }
  [ -s "$_raw" ] || { echo '没有有效规则，保留原有规则' >&2; exit 1; }
  sort -u "$_raw" > "$_sorted" || { echo '规则排序失败' >&2; exit 1; }
  n=$(wc -l < "$_sorted") || exit 1
  n=$(printf '%s' "$n" | tr -d '[:space:]') || exit 1
  case "$n" in *[!0-9]*|'') echo '规则数无效' >&2; exit 1 ;; esac
  if [ "$n" -eq 0 ] || [ "$n" -gt 200000 ]; then
    echo "结果 $n 条无效或异常偏大，保留原有规则" >&2
    exit 1
  fi
  [ ! -L "$OUT" ] && { [ ! -e "$OUT" ] || [ -f "$OUT" ]; } || { echo '导入目标不是普通文件' >&2; exit 1; }
  mv -fT "$_sorted" "$OUT" || { echo '保存导入规则失败' >&2; exit 1; }
  echo "imported=$n"
)

import_mutate() (
  _lock=$DATA/local/.import-mutate.lock
  (umask 077; mkdir "$_lock") || exit 1
  trap 'rmdir "$_lock" 2>/dev/null || :' EXIT
  trap 'exit 1' HUP INT TERM
  "$@"
)
clear_copy() {
  [ ! -L "$OUT" ] || return 1
  if [ ! -e "$OUT" ]; then echo absent; return 0; fi
  [ -f "$OUT" ] && rm -f "$OUT" || return 1
  echo cleared
}
case "$1" in
  scan)  scan ;;
  apply) import_mutate apply all ;;
  apply-selected) shift; import_mutate apply selected "$@" ;;
  clear) import_mutate clear_copy ;;
  status)
    _n=0
    if [ -e "$OUT" ] || [ -L "$OUT" ]; then
      if [ -L "$OUT" ] || [ ! -f "$OUT" ] || [ ! -r "$OUT" ]; then _n=unknown
      else _n=$(grep -c . "$OUT" 2>/dev/null); _rc=$?; [ "$_rc" -le 1 ] || _n=unknown; fi
    fi
    case "$_n" in ''|*[!0-9]*) echo imported=unknown ;; *)
      if [ "$_n" -gt 200000 ]; then echo imported=unknown; echo stale=1; else echo imported=$_n; fi ;;
    esac
    [ "$2" != copy ] || exit 0
    _status_scan=$(mktemp "$DATA/local/.import-status.XXXXXX") || { echo sources=unknown; exit 0; }
    if scan > "$_status_scan"; then _n=$(grep -c . "$_status_scan" 2>/dev/null); _rc=$?; [ "$_rc" -le 1 ] || _n=unknown; echo sources=$_n
    else echo sources=unknown; fi
    rm -f "$_status_scan" ;;
  *) echo "usage: import.sh scan|apply-selected|clear|status"; exit 2 ;;
esac
