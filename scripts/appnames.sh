#!/system/bin/sh
# 输出「包名<TAB>应用名」，供 WebUI 补全应用列表显示名。
# Android 各版本 dumpsys 输出差异很大，这里同时尝试多种来源：
#   1) dumpsys package 里的 application-label（部分 ROM 有）
#   2) pm dump <pkg> 里的 application-label
#   3) dumpsys package 里 nonLocalizedLabel（少见）
# 只输出真拿到名字的，拿不到就不输出，前端会退回显示包名。
if command -v timeout >/dev/null 2>&1; then T="timeout 4"; else T=""; fi
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
CACHE=$DATA/appnames.cache
mkdir -p "$DATA" 2>/dev/null

emit_all() {
  dumpsys package 2>/dev/null | awk '
    /^ *Package \[/ {
      line=$0
      sub(/^ *Package \[/,"",line); sub(/\].*/,"",line)
      cur=line; next
    }
    /application-label:/ && cur!="" {
      line=$0
      sub(/.*application-label:/,"",line)
      sub(/^[ \t]+/,"",line); sub(/[ \t]+$/,"",line)
      gsub(/\047/,"",line)
      if (line!="" && !(cur in seen)) { seen[cur]=1; print cur "\t" line }
    }
  '
}

one_by_one() {
  # 只有少量包时才逐个查（每个包 1~2 次 dumpsys，手机上约 100~300ms）
  # 调用方会先把数量压到 ≤8 个，避免 40 个包串行查询把界面堵住十几秒
  _cnt=0
  for p in "$@"; do
    _cnt=$((_cnt+1))
    [ "$_cnt" -le 8 ] || break
    l=$($T dumpsys package "$p" 2>/dev/null | grep -m1 'application-label:' | sed 's/.*application-label:[[:space:]]*//' | tr -d "\047")
    if [ -z "$l" ]; then
      l=$($T pm dump "$p" 2>/dev/null | grep -m1 'application-label:' | sed 's/.*application-label:[[:space:]]*//' | tr -d "\047")
    fi
    [ -n "$l" ] && printf '%s\t%s\n' "$p" "$l"
  done
}

case "$1" in
  all)
    out=$(emit_all)
    if [ -n "$out" ]; then
      printf '%s\n' "$out"
    fi
    ;;
  get)
    shift
    one_by_one "$@"
    ;;
  *)
    # 无参数：整体导出，命中太少再逐个补
    out=$(emit_all)
    n=$(printf '%s\n' "$out" | grep -c . 2>/dev/null); n=${n:-0}
    if [ "$n" -ge 20 ]; then
      printf '%s\n' "$out"
    else
      pkgs=$(pm list packages 2>/dev/null | sed 's/^package://')
      [ -n "$out" ] && printf '%s\n' "$out"
      one_by_one $pkgs
    fi
    ;;
esac
