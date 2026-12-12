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
mkdir -p "$DATA/local"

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

scan() {   # 列出候选来源（不写入）；同一模块多个 hosts 合并成一行
  for m in "$MODS"/*; do
    [ -d "$m" ] || continue
    id=${m##*/}
    if [ "$id" = "$MYID" ] || [ "$id" = "ksu_adblock" ]; then continue; fi
    case "$m" in *ksu_adblock*) continue ;; esac
    _mid=$(grep -m1 '^id=' "$m/module.prop" 2>/dev/null | cut -d= -f2)
    if [ "$_mid" = "$MYID" ]; then continue; fi
    _files=""; _n=0
    for f in "$m/hosts" "$m/system/etc/hosts" "$m/Host/all" "$m/system/etc/hosts.txt"; do
      [ -f "$f" ] || continue
      _files="$_files $f"
      _k=$(extract < "$f" | sort -u | wc -l)
      _n=$((_n + ${_k:-0}))
    done
    [ -n "$_files" ] && [ "$_n" -ge 10 ] || continue
    name=$(grep -m1 '^name=' "$m/module.prop" 2>/dev/null | cut -d= -f2)
    printf '%s|%s|%s|%s\n' "$id" "${name:-$id}" "$_n" "$(echo $_files | cut -d' ' -f1)"
  done
  # XGuard 运行时的合并结果。
  # 注意：模块卸载后 /data/adb/xguard/ 数据目录通常会保留，
  # 以前无条件列出 → 用户明明没装 XGuard 却每次都扫到它（反馈多次）。
  # 现在区分两种情况：
  #   · 模块还装着（或禁用了）→ 正常列为可导入来源
  #   · 只剩残留数据 → 名称明确标「已卸载·残留」，不假装是已安装模块
  _xg_mod=""
  for d in "$MODS"/xguard "$MODS"/*xguard*; do [ -d "$d" ] && _xg_mod=$d && break; done
  for f in /data/adb/xguard/shield/hosts; do
    [ -f "$f" ] || continue
    n=$(extract < "$f" | sort -u | wc -l)
    [ "${n:-0}" -ge 10 ] || continue
    if [ -n "$_xg_mod" ]; then
      printf '%s|%s|%s|%s\n' "xguard" "XGuard 运行时规则" "$n" "$f"
    else
      printf '%s|%s|%s|%s\n' "xguard" "XGuard 残留规则（模块已卸载）" "$n" "$f"
    fi
  done
}

apply() {
  : > "$OUT.tmp"
  scan | while IFS='|' read -r id name n f; do
    [ -n "$id" ] || continue
    echo "导入 $name（$n 条）" >&2
    # 关键：先抽扫描结果里给出的真实路径 $f。
    # 以前只用 "$MODS/$id/..." 拼路径，XGuard 的规则在 /data/adb/xguard/ 下，
    # 拼出来的路径根本不存在 → 扫描说有几千条，导入却是 0 条（用户反馈"真的有效吗"）
    [ -n "$f" ] && [ -f "$f" ] && extract < "$f" >> "$OUT.tmp"
    # 再把该模块目录下其它 hosts 文件一起抽（同一模块可能有多个）
    for g in "$MODS/$id/hosts" "$MODS/$id/system/etc/hosts" "$MODS/$id/Host/all" "$MODS/$id/system/etc/hosts.txt"; do
      [ -f "$g" ] || continue
      [ "$g" = "$f" ] && continue
      extract < "$g" >> "$OUT.tmp"
    done
  done
  if [ -s "$OUT.tmp" ]; then
    sort -u "$OUT.tmp" > "$OUT"
    n=$(wc -l < "$OUT" | tr -d ' ')
    if [ "$n" -gt 200000 ]; then
      echo "结果 $n 条异常偏大，判定为误扫，已丢弃" >&2
      : > "$OUT"
      echo "imported=0"
      return 0
    fi
    rm -f "$OUT.tmp"
    echo "imported=$n"
  else
    rm -f "$OUT.tmp"
    : > "$OUT"
    echo "imported=0"
  fi
}

case "$1" in
  scan)  scan ;;
  apply) apply ;;
  clear) rm -f "$OUT"; echo cleared ;;
  status)
    _n=0
    if [ -s "$OUT" ]; then _n=$(grep -c . "$OUT" 2>/dev/null); _n=${_n:-0}; fi
    if [ "$_n" -gt 200000 ]; then echo imported=0; echo stale=1; else echo imported=$_n; fi
    echo sources=$(scan | grep -c .) ;;
  *) echo "usage: import.sh scan|apply|clear|status" ;;
esac
