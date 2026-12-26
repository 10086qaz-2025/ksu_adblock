#!/system/bin/sh
# 开屏跳过「规则集」管理
#
# 设计：
#   规则按来源分两组（李跳跳 jtj / GKD gkd），**二选一**——两套规则语义不同，
#   同时用会互相抢点击，所以同一时刻只让一组生效。
#   每组下面可以有多条规则，每条独立「启用 / 改名 / 删除」。
#   规则本体只存本地，界面不显示内容，只显示名字和条数。
#
# 存储：
#   $DATA/ruleset/<id>.txt    规则内容（本模块格式：包名|关键词）
#   $DATA/ruleset/<id>.meta   name|source|enabled|added
#   $DATA/ruleset/src         当前选中的来源（jtj / gkd / 空）
#   $DATA/ruleset/seq         自增编号
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
RS=$DATA/ruleset
RULES=$DATA/skip_rules.txt
mkdir -p "$RS" 2>/dev/null || { echo io-fail; exit 1; }

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi

nl='
'

# 把名字里的分隔符与换行清掉（名字要能安全存进 meta 文件）
clean_name() {
  _cn=$1
  # 界面传来的名字是 b64:xxx，先解码（避免中文/引号被 shell 拆坏）
  case "$_cn" in
    b64:*) _cn=$(printf '%s' "${_cn#b64:}" | base64 -d 2>/dev/null) ;;
  esac
  printf '%s' "$_cn" | tr -d '\n\r' | tr '|' '/' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c1-40
}

meta_get() { # id 字段序号
  [ -f "$RS/$1.meta" ] || return 0
  IFS='|' read -r _n _s _e _a <<__M
$(cat "$RS/$1.meta" 2>/dev/null)
__M
  case "$2" in
    1) printf '%s' "$_n" ;; 2) printf '%s' "$_s" ;;
    3) printf '%s' "$_e" ;; 4) printf '%s' "$_a" ;;
  esac
}

meta_set() { # id name source enabled added
  printf '%s|%s|%s|%s\n' "$2" "$3" "$4" "$5" > "$TX/meta" && mv -f "$TX/meta" "$RS/$1.meta"
}

count_of() {
  if [ ! -s "$RS/$1.txt" ]; then echo 0; return; fi
  _count=$(grep -c '|' "$RS/$1.txt" 2>/dev/null); _rc=$?
  case "$_rc:$_count" in 0:[0-9]*|1:0) printf '%s\n' "$_count" ;; *) return 1 ;; esac
}

# 订阅内容解析：只认「包名|关键词」这一种（本模块格式）。
# 允许 # 注释行和空行；其他格式（hosts、纯域名）跳过，因为它们对「点哪个按钮」没有意义。
parse_any() {
  # ⚠ 必须显式设 OFS='|'：awk 改了 $1 再用 print 会拿 OFS 重建整行，
  # 默认 OFS 是空格，管道符会被悄悄换成空格，规则就全废了。
  $AWK -F'|' 'BEGIN{OFS="|"}
    # 保留组件用的版本化成对规则（#PAIRv1|包名|条件|动作），
    # 其他注释/空行跳过。以前这里直接丢弃所有 # 行，订阅里的配对规则会静默消失。
    /^[[:space:]]*#PAIRv1\|/ {
      print
      next
    }
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*$/ { next }
    NF>=2 {
      p=$1; gsub(/^[[:space:]]+|[[:space:]]+$/,"",p)
      if (p !~ /^[A-Za-z][A-Za-z0-9_.]*$/) next      # 第一列必须是包名
      $1=p
      print
    }'
}

# 合并「当前来源里启用的规则」→ $DATA/skip_rules.txt，再同步给无障碍 APK
apply() {
  _src=$(cat "$RS/src" 2>/dev/null)
  : > "$TX/merged" || return 1
  if [ -n "$_src" ]; then
    for _m in "$RS"/*.meta; do
      [ -f "$_m" ] || continue
      _id=${_m##*/}; _id=${_id%.meta}
      [ "$(meta_get "$_id" 2)" = "$_src" ] || continue
      [ "$(meta_get "$_id" 3)" = "1" ] || continue
      if [ -s "$RS/$_id.txt" ]; then cat "$RS/$_id.txt" >> "$TX/merged" || return 1; fi
    done
  fi
  if [ -s "$TX/merged" ]; then
    # 去重后落盘
    $AWK -F'|' 'NF>=2 && !seen[$0]++' "$TX/merged" > "$TX/rules" || return 1
  else
    # 没有启用规则：写空文件（兜底还有「跳过」默认匹配，APK 不该乱点）
    : > "$TX/rules" || return 1
  fi
  mv -f "$TX/rules" "$RULES" || return 1
  # 同步给 APK；保留失败诊断，调用方负责回滚内部规则。
  if [ -f "$MODDIR/scripts/skipapk.sh" ]; then
    _syncing=1
    sh "$MODDIR/scripts/skipapk.sh" sync >/dev/null || { _syncing=0; return 1; }
    _published=1
    _syncing=0
  fi
  echo ok
}

# One lock covers the complete read-modify-apply operation. Never acquire it
# from apply(): callers already own it. A stale lock requires manual removal.
case "$1" in
  add|toggle|del|rename|apply) _write=1 ;;
  src) [ -n "$2" ] && _write=1 ;;
esac
if [ "${_write:-0}" = 1 ]; then
  LOCK=$DATA/.skiprules.lock
  _tries=0
  until mkdir "$LOCK" 2>/dev/null; do
    _tries=$((_tries+1)); [ "$_tries" -lt 30 ] || { echo lock-fail; exit 1; }
    sleep 1
  done
  TX=$LOCK/work
  mkdir -p "$TX/backup" || { rmdir "$LOCK"; echo io-fail; exit 1; }
  # Backup only managed files; unrelated files are never removed on rollback.
  for _f in "$RS"/*.meta "$RS"/*.txt "$RS/src" "$RS/seq" "$RULES"; do
    [ -f "$_f" ] || continue
    if [ "$_f" = "$RULES" ]; then _dest=$TX/backup/.rules; else _dest=$TX/backup/${_f##*/}; fi
    cp -p "$_f" "$_dest" || { rm -rf "$LOCK"; echo io-fail; exit 1; }
  done
  _committed=0
  _syncing=0
  _published=0
  _uncertain=0
  cleanup() {
    if [ "$_committed" != 1 ]; then
      if [ "$_uncertain" = 1 ] || [ "$_published" = 1 ]; then
        echo "rollback-uncertain: inspect internal and APK rules; backup retained at $TX/backup" >&2
        return
      fi
      _restore_failed=0
      rm -f "$RS"/*.meta "$RS"/*.txt "$RS/src" "$RS/seq" "$RULES" || _restore_failed=1
      for _f in "$TX/backup"/*; do
        [ -f "$_f" ] || continue
        cp -p "$_f" "$RS/${_f##*/}" || _restore_failed=1
      done
      if [ -f "$TX/backup/.rules" ]; then cp -p "$TX/backup/.rules" "$RULES" || _restore_failed=1; fi
      if [ "$_restore_failed" = 1 ]; then
        echo "rollback-fail: backup retained at $TX/backup" >&2
        return
      fi
    fi
    rm -rf "$LOCK"
  }
  trap 'cleanup' EXIT
  trap '[ "$_syncing" = 1 ] && _uncertain=1; exit 1' HUP INT TERM
fi

case "$1" in
  src)      # src          → 读取当前来源
            # src jtj|gkd  → 切换来源（会重算生效规则）
    if [ -z "$2" ]; then cat "$RS/src" 2>/dev/null; exit 0; fi
    case "$2" in
      jtj|gkd) printf '%s' "$2" > "$TX/src" && mv -f "$TX/src" "$RS/src" && apply || { echo apply-fail; exit 1; } ;;
      '') rm -f "$RS/src" 2>/dev/null; apply ;;
      *) echo "bad-src"; exit 1 ;;
    esac ;;

  list)     # 输出：id|名称|来源|启用|条数
    for _m in "$RS"/*.meta; do
      [ -f "$_m" ] || continue
      _id=${_m##*/}; _id=${_id%.meta}
      # Read metadata as data, never source/eval it. A single read also avoids
      # three cat processes and cannot mix fields from different replacements.
      _n= _s= _e= _a=
      { IFS='|' read -r _n _s _e _a < "$_m" || :; } 2>/dev/null
      printf '%s|%s|%s|%s|%s\n' "$_id" "$_n" "$_s" "$_e" "$(count_of "$_id")"
    done ;;

  add)      # add <jtj|gkd> <名称> [订阅URL]   ← 无 URL 时从 stdin 读规则正文
    _src=$2; _nm=$(clean_name "$3"); _url=$4
    case "$_src" in jtj|gkd) ;; *) echo "bad-src"; exit 1 ;; esac
    [ -n "$_nm" ] || _nm="$_src 规则"
    # 序号只在真正导入成功后才推进，失败不该白占一个编号
    _seq=$(cat "$RS/seq" 2>/dev/null); _seq=${_seq:-0}
    case "$_seq" in *[!0-9]*) echo bad-seq; exit 1 ;; esac
    _seq=$((_seq+1))
    while [ -e "$RS/r$_seq.meta" ] || [ -e "$RS/r$_seq.txt" ]; do _seq=$((_seq+1)); done
    _id="r$_seq"
    _added_id=$_id
    if [ -n "$_url" ]; then
      # 订阅格式：下载后按本模块格式解析
      _raw=$RS/.dl.$$
      # 依次试 curl / wget / busybox wget，并带 UA（部分图床/订阅站会拒默认 UA）。
      # 三者都没有时明确报 no-downloader，而不是笼统的下载失败。
      _UA='Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/120 Mobile Safari/537.36'
      _got=0
      if command -v curl >/dev/null 2>&1; then
        curl -fsSL -A "$_UA" --max-time 90 "$_url" -o "$_raw" 2>/dev/null && _got=1
      fi
      if [ "$_got" = 0 ] && command -v wget >/dev/null 2>&1; then
        wget -q -T 90 -U "$_UA" -O "$_raw" "$_url" 2>/dev/null && _got=1
      fi
      if [ "$_got" = 0 ] && [ -n "$BB" ] && $BB wget --help >/dev/null 2>&1; then
        $BB wget -q -T 90 -O "$_raw" "$_url" 2>/dev/null && _got=1
      fi
      if [ "$_got" = 0 ] && ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        rm -f "$_raw"; echo "no-downloader"; exit 1
      fi
      if [ "$_got" != 1 ] || [ ! -s "$_raw" ]; then rm -f "$_raw"; echo "dl-fail"; exit 1; fi
      # JSON（李跳跳 / GKD）只能由浏览器端解析（那边有 json5 和 hashCode 反查），
      # shell 没有 JSON 解析器，直接说清楚，别假装「内容为空」。
      case "$(head -c 200 "$_raw" | tr -d ' \t\r\n')" in
        '['*|'{'*) rm -f "$_raw"; echo "need-browser"; exit 1 ;;
      esac
      parse_any < "$_raw" > "$TX/import" || { echo io-fail; exit 1; }
      _n=$(wc -l < "$TX/import")
      rm -f "$_raw"
    else
      cat > "$TX/import" || { echo io-fail; exit 1; }
      _n=$(grep -c '|' "$TX/import" 2>/dev/null || :)
    fi
    [ "$_n" -gt 0 ] 2>/dev/null || { rm -f "$RS/$_id.txt"; echo "empty"; exit 1; }
    mv -f "$TX/import" "$RS/$_id.txt" &&
    printf '%s\n' "$_seq" > "$TX/seq" && mv -f "$TX/seq" "$RS/seq" &&
    meta_set "$_id" "$_nm" "$_src" 1 "$(date '+%m-%d %H:%M')" &&
    printf '%s' "$_src" > "$TX/src" && mv -f "$TX/src" "$RS/src" &&
    apply || { echo apply-fail; exit 1; }
    echo "added:$_added_id:$_n" ;;

  rename)   # rename <id> <新名称>
    _id=$2; _nm=$(clean_name "$3")
    case "$_id" in r[0-9]*) case "${_id#r}" in *[!0-9]*) echo no-rule; exit 1 ;; esac ;; *) echo no-rule; exit 1 ;; esac
    [ -f "$RS/$_id.meta" ] || { echo "no-rule"; exit 1; }
    [ -n "$_nm" ] || { echo "empty-name"; exit 1; }
    meta_set "$_id" "$_nm" "$(meta_get "$_id" 2)" "$(meta_get "$_id" 3)" "$(meta_get "$_id" 4)" || { echo io-fail; exit 1; }
    echo ok ;;

  toggle)   # toggle <id> <0|1>
    _id=$2; _v=$3
    case "$_id" in r[0-9]*) case "${_id#r}" in *[!0-9]*) echo no-rule; exit 1 ;; esac ;; *) echo no-rule; exit 1 ;; esac
    [ -f "$RS/$_id.meta" ] || { echo "no-rule"; exit 1; }
    case "$_v" in 0|1) ;; *) echo "bad-value"; exit 1 ;; esac
    meta_set "$_id" "$(meta_get "$_id" 1)" "$(meta_get "$_id" 2)" "$_v" "$(meta_get "$_id" 4)" && apply || { echo apply-fail; exit 1; } ;;

  del)      # del <id>
    _id=$2
    case "$_id" in r[0-9]*) case "${_id#r}" in *[!0-9]*) echo no-rule; exit 1 ;; esac ;; *) echo no-rule; exit 1 ;; esac
    [ -f "$RS/$_id.meta" ] || { echo "no-rule"; exit 1; }
    rm -f "$RS/$_id.meta" "$RS/$_id.txt" && apply || { echo apply-fail; exit 1; } ;;

  apply) apply || { echo apply-fail; exit 1; } ;;

  *) echo "usage: skiprules.sh src [jtj|gkd]|list|add <src> <name> [url]|rename <id> <name>|toggle <id> 0/1|del <id>|apply" ;;
esac
_committed=1
