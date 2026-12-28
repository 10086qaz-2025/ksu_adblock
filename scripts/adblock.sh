#!/system/bin/sh
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
LISTS=$DATA/lists
HOSTS=${ADB_HOSTS:-$MODDIR/system/etc/hosts}
CONF=$DATA/sources.conf
WL=$DATA/whitelist.txt
BL=$DATA/blacklist.txt
# 规则生成逻辑的版本号：改了 build 的过滤规则就跟着版本号一起加。
# 升级安装时 customize.sh 发现和手机上记录的不一致，会离线重新生成一次 ——
# 旧版生成的规则副本不会自己变（例如强制拦截被旧白名单逻辑放行），不重建要等下次更新才换
BUILDREV=136

BB=
for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do
  [ -x "$p" ] && BB=$p && break
done
[ -z "$BB" ] && BB=$(command -v busybox 2>/dev/null)
if [ -n "$BB" ]; then AWK="$BB awk"; else AWK=awk; fi
# curl 探测：PATH 里没有时试绝对路径，再试 toybox 的 curl 小程序
# （部分 HyperOS 没有 /system/bin/curl，但有 toybox curl；都没有时才退 busybox wget，
#   而 busybox wget 拉不动部分代理站——酷安用户实测踩过）
CURL=""
if command -v curl >/dev/null 2>&1; then CURL=curl
else
  for _c in /system/bin/curl /system_ext/bin/curl /system/bin/toybox; do
    [ -e "$_c" ] || continue
    case "$_c" in
      *toybox) "$_c" curl --help >/dev/null 2>&1 && { CURL="$_c curl"; break; } ;;
      *) [ -x "$_c" ] && { CURL="$_c"; break; } ;;
    esac
  done
fi

if [ "$1" = stage-hosts ] || [ "$1" = boot-hosts ] || [ "$1" = check-status ] ||
   [ "$1" = uninstall-unmount ] || [ "$1" = stop-tasks ]; then
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || exit 1
else
  mkdir -p "$LISTS" "$DATA/local"
fi
# 锁目录的创建是唯一的仲裁点。不能凭 PID/年龄删除已有目录：创建者可能
# 尚未写 PID、被暂停、或 PID 已复用；检查后删除也会与新持有者竞争。
if [ "$1" = update ]; then
  UPDATE_LOCK=$DATA/update.lock
  if ! mkdir "$UPDATE_LOCK" 2>/dev/null; then
    echo 'UPDATE_BUSY: 已有更新任务或未清理的更新锁'
    exit 1
  fi
  echo "$$" > "$UPDATE_LOCK/pid" || { rmdir "$UPDATE_LOCK" 2>/dev/null; exit 1; }
  update_unlock() {
    [ "$(cat "$UPDATE_LOCK/pid" 2>/dev/null)" = "$$" ] || return
    rm -f "$UPDATE_LOCK/pid" "$UPDATE_LOCK/sources"; rmdir "$UPDATE_LOCK" 2>/dev/null
  }
  # 自动更新的共享日志只能由持锁者打开；并发失败不能截断它。
  if [ "${ADB_UPDATE_LOG:-0}" = 1 ]; then exec > "$DATA/update.log" 2>&1; fi
fi
# 按本次开机 ID 命名锁：重启后不再受上次遗留锁阻塞，也不删除未知所有者的锁。
_conf_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
case "$_conf_boot" in ''|*[!A-Fa-f0-9-]*) _conf_boot=unknown ;; esac
CONF_LOCK=$DATA/sources.lock.$_conf_boot
CONF_LOCKED=0
BUILD_LOCKED=0
STATE_LOCK=$DATA/state.lock.$_conf_boot
STATE_LOCKED=0
state_lock() {
  [ "${ADB_STATE_LOCK_HELD:-0}" = 1 ] && return 0
  _state_wait=0
  until mkdir "$STATE_LOCK" 2>/dev/null; do
    [ "$1" != nowait ] || return 1
    _state_wait=$((_state_wait + 1))
    [ "$_state_wait" -lt 10 ] || { echo '状态锁被占用，未修改暂停状态，请重试' >&2; return 1; }
    sleep 1
  done
  STATE_LOCKED=1
  ADB_STATE_LOCK_HELD=1; export ADB_STATE_LOCK_HELD
}
conf_unlock() {
  if [ "$CONF_LOCKED" = 1 ]; then
    rmdir "$CONF_LOCK" 2>/dev/null
    CONF_LOCKED=0
  fi
}
cleanup_locks() {
  [ "$STATE_LOCKED" != 1 ] || rmdir "$STATE_LOCK" 2>/dev/null
  conf_unlock
  [ "$BUILD_LOCKED" != 1 ] || build_unlock
  [ -z "$UPDATE_LOCK" ] || update_unlock
}
trap 'cleanup_locks' EXIT
trap 'exit 1' HUP INT TERM
case "$1" in
  pause|resume|suspend|unsuspend|stage-hosts|queue-hosts-off|cancel-hosts-off|enable|disable|rollback|lowdetect) state_lock || exit 1 ;;
  boot-hosts) state_lock nowait || exit 1 ;;
esac
# 卸载命令不参与规则生成/配置读者之间的互斥，也不创建锁；
# 它们只做进程停止与自有挂载清理，并在文件里做归属核对。

conf_lock() {
  _wait=0
  until mkdir "$CONF_LOCK" 2>/dev/null; do
    _wait=$((_wait + 1))
    if [ "$_wait" -ge 30 ]; then
      echo '配置锁被占用或异常退出后遗留，未修改规则源；请重启后重试' >&2
      return 1
    fi
    sleep 1
  done
  CONF_LOCKED=1
}
build_lock() {
  _bl=$DATA/build.lock; _i=0
  while ! mkdir "$_bl" 2>/dev/null; do
    [ "$1" != nowait ] || return 1
    _i=$((_i+1)); [ "$_i" -ge 120 ] && { echo 'build-lock-timeout: 重建锁被占用或异常退出后遗留，请人工核查' >&2; return 1; }
    sleep 0.5 2>/dev/null || sleep 1
  done
  echo $$ > "$_bl/pid" 2>/dev/null || { rm -f "$_bl/pid"; rmdir "$_bl" 2>/dev/null; return 1; }
  BUILD_LOCKED=1
}
build_unlock() {
  [ "$BUILD_LOCKED" = 1 ] || return 0
  if [ "${BUILD_CONF_LOCKED:-0}" = 1 ]; then
    conf_unlock
    BUILD_CONF_LOCKED=0
  fi
  [ "$(cat "$DATA/build.lock/pid" 2>/dev/null)" = "$$" ] || return 1
  rm -f "$DATA/build.lock/pid" && rmdir "$DATA/build.lock" 2>/dev/null || return 1
  BUILD_LOCKED=0
}
# These checks assume a private DATA directory and cooperating writers holding
# build.lock. Shell cannot provide compare-and-swap against a hostile root
# process between the final check and rename.
build_target_state() {
  _bt_path=$1
  [ ! -L "$_bt_path" ] || return 1
  if [ ! -e "$_bt_path" ]; then printf 'absent\n'; return 0; fi
  [ -f "$_bt_path" ] && [ -r "$_bt_path" ] || return 1
  _bt_mode=$(stat -c '%a' "$_bt_path" 2>/dev/null) || return 1
  case "$_bt_mode" in
    [0-7][0145][0145]) : ;;
    666)
      # A known older generation could publish a writable full copy. Only
      # accept it as a target to replace; never chmod or reuse it as input.
      [ "$_bt_path" = "$DATA/hosts.full" ] && [ "${BUILD_LEGACY_FULL_ALLOWED:-0}" = 1 ] || return 1
      [ "$(head -c 14 "$_bt_path" 2>/dev/null)" = '# ksu_adblock' ] || return 1 ;;
    *) return 1 ;;
  esac
  _bt_stat=$(stat -c '%u:%h:%d:%i:%s:%Y:%Z' "$_bt_path" 2>/dev/null) || return 1
  case "$_bt_stat" in 0:1:*) : ;; *) return 1 ;; esac
  if command -v cksum >/dev/null 2>&1; then _bt_sum=$(cksum "$_bt_path" 2>/dev/null) || return 1
  elif [ -n "$BB" ]; then _bt_sum=$("$BB" cksum "$_bt_path" 2>/dev/null) || return 1
  else return 1; fi
  printf '%s:%s:%s\n' "$_bt_mode" "$_bt_stat" "$_bt_sum"
}
build_targets_check() {
  [ "$(build_target_state "$DATA/hosts.full")" = "$BUILD_FULL_STATE" ] &&
    [ "$(build_target_state "$DATA/build.rev")" = "$BUILD_REV_STATE" ]
}
build_targets_init() {
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || return 1
  _bt_dir=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || return 1
  case "$_bt_dir" in
    0:[0-7][0145][0145]) : ;;
    *)
      # 旧版本/部分管理器用 umask 002 创建目录（0775/0777），此前会直接
      # 拒绝重建，表现为规则无法生成或挂载失效。先收紧写权限，仍不满足
      # 则只告警继续，不再让整个构建失败。
      case "$_bt_dir" in
        0:*) chmod go-w "$DATA" 2>/dev/null || : ;;
      esac
      _bt_dir=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || return 1
      case "$_bt_dir" in
        0:[0-7][0145][0145]) : ;;
        *) echo 'build: 数据目录权限较宽，继续生成但建议收紧' >&2 ;;
      esac ;;
  esac
  BUILD_REV_STATE=$(build_target_state "$DATA/build.rev") || return 1
  BUILD_LEGACY_FULL_ALLOWED=0
  if [ "$BUILD_REV_STATE" != absent ]; then
    # Bound input and require exactly one decimal line, including a newline.
    _bt_size=$(stat -c '%s' "$DATA/build.rev" 2>/dev/null) || return 1
    case "$_bt_size" in ''|*[!0-9]*|???*) return 1 ;; esac
    [ "$_bt_size" -le 11 ] || return 1
    _bt_rev=$(cat "$DATA/build.rev" 2>/dev/null) || return 1
    case "$_bt_rev" in ''|*[!0-9]*|???????????*) return 1 ;; esac
    [ "$_bt_size" -eq $((${#_bt_rev} + 1)) ] || return 1
    case "$_bt_rev" in 131|132|133) BUILD_LEGACY_FULL_ALLOWED=1 ;; esac
  fi
  BUILD_FULL_STATE=$(build_target_state "$DATA/hosts.full") || return 1
  BUILD_REPLACE_LEGACY=0
  case "$BUILD_FULL_STATE" in 666:*) BUILD_REPLACE_LEGACY=1 ;; esac
  build_targets_check
}
wl_pending() { [ -e "$DATA/.whitelist.pending" ] || [ -L "$DATA/.whitelist.pending" ]; }
wl_init_locked() {
  wl_pending && { echo '白名单事务未完成，保留现场，请人工核查' >&2; return 1; }
  [ ! -L "$WL" ] && [ ! -d "$WL" ] && [ ! -L "$DATA/whitelist.init" ] && [ ! -d "$DATA/whitelist.init" ] || return 1
  { [ ! -e "$WL" ] || [ -f "$WL" ]; } && { [ ! -e "$DATA/whitelist.init" ] || [ -f "$DATA/whitelist.init" ]; } || return 1
  if [ -s "$WL" ]; then
    [ -f "$DATA/whitelist.init" ] || : > "$DATA/whitelist.init" || return 1
  elif [ ! -f "$DATA/whitelist.init" ] && [ -f "$MODDIR/rules/whitelist.default" ]; then
    _wi_tmp=$(mktemp "$DATA/.whitelist-init.XXXXXXXX") || return 1
    if ! cp "$MODDIR/rules/whitelist.default" "$_wi_tmp" || ! mv -fT "$_wi_tmp" "$WL"; then rm -f "$_wi_tmp"; return 1; fi
    : > "$DATA/whitelist.init" || return 1
  fi
  if [ ! -e "$WL" ]; then
    _wi_tmp=$(mktemp "$DATA/.whitelist-init.XXXXXXXX") || return 1
    if ! mv -fT "$_wi_tmp" "$WL"; then rm -f "$_wi_tmp"; return 1; fi
  fi
}
# 白名单初始化（修正 v3.9.3~v3.9.4 标记法的反作用：升级时会把用户已有白名单整个覆盖成默认）：
#   - 已有内容 → 用户数据，绝不覆盖，只补建标记
#   - 空文件 + 无标记 → 旧版遗留的空文件，铺默认值
#   - 空文件 + 有标记 → 用户主动清空，尊重，不补
if [ "$1" = whitelist_init ]; then
  build_lock || exit 1
  wl_init_locked || { echo '白名单初始化失败，请人工核查' >&2; exit 1; }
  build_unlock || exit 1
  exit 0
fi
# 卸载命令只做停止与自有挂载清理：不初始化白名单、不写规则源、不生成锁。
if [ "$1" = uninstall-unmount ] || [ "$1" = stop-tasks ]; then
  :
elif [ "$1" != stage-hosts ] && [ "$1" != boot-hosts ] && [ "$1" != check-status ]; then
if wl_pending; then
  : # 状态查询仍可用；保存和生成规则会在持锁后拒绝未完成事务。
elif [ ! -f "$WL" ] || [ -L "$WL" ] || [ ! -f "$DATA/whitelist.init" ] || [ -L "$DATA/whitelist.init" ]; then
  build_lock || exit 1
  wl_init_locked || { echo '白名单初始化失败，请人工核查' >&2; exit 1; }
  build_unlock || exit 1
fi
if [ ! -e "$BL" ] && [ ! -L "$BL" ]; then
  (umask 077; set -C; : > "$BL") 2>/dev/null || :
fi
# 强制拦截清单同理：首次安装（或用户删掉后）自动铺默认值，
# 否则 XSOF 那 4 个和 10007 冲突的域名会被默认白名单放行，监控拦截失效。
if [ ! -f "$DATA/force_block.txt" ] && [ -f "$MODDIR/rules/force_block.default" ]; then
  grep -vE '^[[:space:]]*#|^[[:space:]]*$' "$MODDIR/rules/force_block.default" > "$DATA/force_block.txt" 2>/dev/null
fi
[ -f "$DATA/mirrors.txt" ] || printf '# 每行一个 GitHub 代理前缀，会拼在原始链接前面，例如：\n# https://<代理域名>/\n' > "$DATA/mirrors.txt"
fi

DEF=$MODDIR/rules/sources.default
# 首次创建；升级时合并新增来源，保留用户已设置的开关，并刷新名称/链接
# 自定义规则源同步：custom_sources.txt 每行「名称|链接」→ custom_ 条目写进 sources.conf。
# 放在入口处，任何子命令（sources/rebuild/update/fetch）触发都会自动补齐，
# 「文件写成功但没进 conf」的半失败状态下次操作自愈，规则列表永远看得到自定义源。
# 界面不自己解析这个文件：有效行、编号、删行都以下面这几个函数为准（custom_add / custom_del / sources）
_nl='
'
cs_norm() { # 标准输入 → 每行去掉 \r 和首尾空白，竖线两侧的空白也去掉
  tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]*|[[:space:]]*/|/'; }
cs_parse() { # 一行（已标准化）→ CS_OK=1 有效 / CS_NM 名称 / CS_URL 链接
  # 注意：mksh（手机上的 sh）把模式里不带引号的 | 当成「或」，电脑上的 bash 当普通字符。
  # 所以这里拆分用的 | 全部加引号，也不能写成 case 的 '[|]*' 模式
  CS_OK=0; CS_NM=''; CS_URL=''
  _r=${1#*"|"}                        # 竖线后面的部分；没有竖线时等于整行
  if [ "$_r" = "$1" ]; then
    case "$1" in
      http://*|https://*) CS_URL=$1; CS_NM=${1#*://}; CS_NM=${CS_NM%%/*} ;;   # 整行就是链接：用域名当名称
      *) CS_NM=$1 ;;
    esac
  else
    CS_NM=${1%%"|"*}; CS_URL=${1#"$CS_NM"}; CS_URL=${CS_URL#"|"}   # 以 | 开头时名称为空
  fi
  case "$CS_URL" in http://*|https://*) ;; *) return 0 ;; esac
  case "$CS_NM" in ''|'#'*) return 0 ;; esac
  CS_OK=1
}
cs_id() { # 链接 → custom_ + 16 位十六进制摘要
  # 用 awk 算（脚本本来就离不开 awk），不依赖手机上有没有 sha256sum：
  # 同一台手机上不管从界面、开机脚本还是定时任务调用，算出来的编号都一样。
  # 以前没有摘要工具时会退回「第几条」当编号，两条调用路径一不一致，规则文件就会被当成已删除的源清掉
  printf '%s' "$1" | LC_ALL=C $AWK '{
    s = $0; a = 5381; b = 52711; c = 6967; d = 4337
    for (i = 1; i <= length(s); i++) {
      ch = substr(s, i, 1)
      k = index("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-._~:/?#[]@!$&()*+,;=%", ch)
      if (k == 0) k = 64
      a = (a * 33 + k) % 65521; b = (b * 31 + k) % 65519
      c = (c * 29 + k) % 65517; d = (d * 23 + k) % 65509
    }
    printf "custom_%04x%04x%04x%04x\n", a, b, c, d }'
}
cs_lookup() { # 链接 → 在 sources.conf 里找到这一条，结果放 CS_ID / CS_EN / CS_NM；找不到返回 1
  CS_ID=''; CS_EN=1; CS_NM=''
  while IFS='|' read -r _id _en _name _url; do
    case "$_id" in custom_*) [ "$_url" = "$1" ] && { CS_ID=$_id; CS_EN=$_en; CS_NM=$_name; return 0; } ;; esac
  done < "$CONF"
  return 1
}
sync_custom() {
  _cf=$DATA/custom_sources.txt
  [ -f "$CONF" ] || return 0
  _tmp=$DATA/.csync.$$
  sync_fail() {
    rm -f "$CONF.sync.$$" "$_tmp" "$_tmp.raw"
    # 删除操作若已替换清单，尽量还原；还原失败时保留备份供恢复。
    if [ -n "${_cs_restore:-}" ]; then mv -f "$_cs_restore" "$DATA/custom_sources.txt" 2>/dev/null || echo "原清单保存在 $_cs_restore" >&2; fi
    echo '自定义源同步失败' >&2; exit 1
  }
  # grep 的 1 表示没有匹配行，不是读取失败。
  grep -v '^custom_' "$CONF" > "$CONF.sync.$$" 2>/dev/null; _rc=$?
  [ "$_rc" -le 1 ] || sync_fail
  [ -s "$CONF.sync.$$" ] || sync_fail
  # 已经关掉的自定义源按链接记住：重新同步时保持关闭。
  # 以前每次同步都写成「开」，关掉的开关一重建又亮回去
  _off=$_nl; _old_ids=$_nl
  while IFS='|' read -r _id _en _name _url; do
    case "$_id" in custom_*)
      _old_ids="$_old_ids$_id$_nl"
      if [ "$_en" = 0 ]; then _off="$_off$_url$_nl"; fi ;;
    esac
  done < "$CONF" || sync_fail
  _ids=$_nl; _urls=$_nl; n=0
  # 缺失不等于用户明确清空：保留旧配置/缓存，允许暂停等无关操作，但拒绝修改源清单。
  if [ ! -e "$_cf" ] && [ ! -L "$_cf" ] && [ "$_old_ids" != "$_nl" ]; then
    rm -f "$CONF.sync.$$" "$_tmp" "$_tmp.raw"
    _CS_MANIFEST_UNKNOWN=1
    echo '自定义源清单缺失，已保留旧配置和缓存' >&2
    return 0
  fi
  if [ -e "$_cf" ] || [ -L "$_cf" ]; then
    tr -d '\r' < "$_cf" > "$_tmp.raw" 2>/dev/null || sync_fail
    sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]*|[[:space:]]*/|/' < "$_tmp.raw" > "$_tmp" 2>/dev/null || sync_fail
    # 「|| [ -n "$line" ]」：界面写出的清单最后一行常没有结尾换行，纯 while read 会把它整行跳过
    # （只加一个自定义源时就会出现「文件里有、配置里没有」）
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      cs_parse "$line"
      [ "$CS_OK" = 1 ] || continue
      # 同一个链接写了两遍：只认第一条
      case "$_urls" in *"${_nl}${CS_URL}${_nl}"*) continue ;; esac
      _urls="$_urls$CS_URL$_nl"
      n=$((n+1))
      # 编号取链接摘要：链接不变编号就不变。旧版按「第几条」编号，删掉一条后面的全部前移，
      # 新加的会顶替旧编号、继承旧编号已下载的规则文件 —— 列表里是新源，生效的却是旧规则
      _id=$(cs_id "$CS_URL") || sync_fail
      [ -n "$_id" ] || sync_fail
      _en=1; case "$_off" in *"${_nl}${CS_URL}${_nl}"*) _en=0 ;; esac
      printf '%s\n' "$_id|$_en|$CS_NM|$CS_URL" >> "$CONF.sync.$$" || sync_fail
      _ids="$_ids$_id$_nl"
      # 旧数字编号按 URL 识别，不按当前行号猜；先复制保留原件，再提交新配置。
      _legacy_id=
      while IFS='|' read -r _legacy _legacy_en _legacy_name _legacy_url; do
        case "$_legacy" in custom_*) _suffix=${_legacy#custom_}; case "$_suffix" in ''|*[!0-9]*) continue ;; esac
          if [ "$_legacy_url" = "$CS_URL" ]; then _legacy_id=$_legacy; break; fi ;;
        esac
      done < "$CONF" || sync_fail
      if [ -n "$_legacy_id" ] && [ ! -e "$LISTS/$_id.txt" ] && [ ! -L "$LISTS/$_id.txt" ] && [ -s "$LISTS/$_legacy_id.txt" ]; then
        _migration=$(mktemp "$LISTS/.custom-migrate.XXXXXX") || sync_fail
        if ! cp "$LISTS/$_legacy_id.txt" "$_migration" || ! mv -f "$_migration" "$LISTS/$_id.txt"; then rm -f "$_migration"; sync_fail; fi
      fi
      if [ -n "$_legacy_id" ] && [ -f "$LISTS/.$_legacy_id.date" ] && [ ! -e "$LISTS/.$_id.date" ] && [ ! -L "$LISTS/.$_id.date" ]; then
        _migration=$(mktemp "$LISTS/.custom-date.XXXXXX") || sync_fail
        if ! cp "$LISTS/.$_legacy_id.date" "$_migration" || ! mv -f "$_migration" "$LISTS/.$_id.date"; then rm -f "$_migration"; sync_fail; fi
      fi
    done < "$_tmp" || sync_fail
  fi
  if ! cmp -s "$CONF.sync.$$" "$CONF" 2>/dev/null; then
    chmod 600 "$CONF.sync.$$" 2>/dev/null || sync_fail
    mv -f "$CONF.sync.$$" "$CONF" || sync_fail
  fi
  rm -f "$CONF.sync.$$"
  rm -f "$_tmp" "$_tmp.raw"
  # 只有明确删除来源时才清理登记过且不再使用的缓存；后台同步保留不明缓存。
  if [ "${_cs_delete_requested:-0}" = 1 ]; then
    for _f in "$LISTS"/custom_*.txt; do
      [ -f "$_f" ] || continue
      _id=${_f##*/}; _id=${_id%.txt}
      case "$_old_ids" in
        *"${_nl}${_id}${_nl}"*) case "$_ids" in *"${_nl}${_id}${_nl}"*) ;; *) rm -f "$_f" "$LISTS/.$_id.date" ;; esac ;;
      esac
    done
  fi
}
merge_sources() {
  [ -s "$DEF" ] || return 0
  _sm_input=$CONF
  if [ ! -e "$CONF" ] && [ ! -L "$CONF" ]; then _sm_input=/dev/null
  else [ -f "$CONF" ] && [ ! -L "$CONF" ] && [ -r "$CONF" ] || return 1; fi
  _sm_tmp=$(umask 077; mktemp "$DATA/.sources-merge.XXXXXXXX") || return 1
  # Put metadata and effective settings in the same atomic publication;
  # comments are deliberately ignored by the existing rule/source readers.
  if $AWK -F'|' -v OFS='|' '
    FILENAME==ARGV[1] {
      if ($1=="" || $1~/^#/) next
      if (NF!=4 || $1 !~ /^[A-Za-z0-9_-]+$/ || $2 !~ /^[01]$/ || $1 in defaults) bad=1
      idx[++n]=$1; defaults[$1]=$2; title[$1]=$3; url[$1]=$4; next
    }
    /^#ksu-sources-schema/ {if ($0!="#ksu-sources-schema=1" || ++schema>1) bad=1; next}
    /^#ksu-source-choice/ {
      if ($1!="#ksu-source-choice" || NF!=3 || $2 !~ /^[A-Za-z0-9_-]+$/ || $3 !~ /^[01]$/ || $2 in choice) bad=1
      else {order[++m]=$2; choice[$2]=$3}
      next
    }
    $1=="" || $1~/^#/ {next}
    {
      if (NF!=4 || $1 !~ /^[A-Za-z0-9_-]+$/ || $2 !~ /^[01]$/ || seen[$1]++) {bad=1; next}
      if ($1~/^custom_/) custom[++c]=$0
      else {oldidx[++k]=$1; old[$1]=$2}
    }
    END {
      if (bad || !n || (!schema && m)) exit 1
      # Legacy records have no intent metadata. Pin their existing choice;
      # new/default-managed sources follow the shipped default on upgrades.
      if (!schema) for (i=1;i<=k;i++) {id=oldidx[i]; order[++m]=id; choice[id]=old[id]}
      print "#ksu-sources-schema=1"
      for(i=1;i<=m;i++) {id=order[i]; print "#ksu-source-choice", id, choice[id]}
      for(i=1;i<=n;i++) {id=idx[i]; print id, ((id in choice)?choice[id]:defaults[id]), title[id], url[id]}
      for(i=1;i<=c;i++) print custom[i]
    }' "$DEF" "$_sm_input" > "$_sm_tmp" &&
    { cmp -s "$_sm_tmp" "$CONF" || mv -fT "$_sm_tmp" "$CONF"; }; then
    rm -f "$_sm_tmp"; return 0
  fi
  rm -f "$_sm_tmp"; return 1
}
if [ "$1" != stage-hosts ] && [ "$1" != boot-hosts ] && [ "$1" != check-status ] &&
   [ "$1" != uninstall-unmount ] && [ "$1" != stop-tasks ]; then
  conf_lock || exit 1
  if ! merge_sources; then
    SOURCE_CONFIG_UNKNOWN=1
    echo '规则源配置异常或版本不支持，未自动覆盖' >&2
    case "$1" in status|home|status-desc|check|pause|resume|suspend|unsuspend|enable|disable|repair|mount|rollback|lowdetect) ;;
      *) exit 1 ;; esac
  else
    sync_custom
  fi
  if [ "$1" = update ]; then
    UPDATE_CFG_COPY=$UPDATE_LOCK/sources
    (umask 077; set -C; cat "$CONF" > "$UPDATE_CFG_COPY") || exit 1
  fi
  case "$1" in source_set|custom_add|custom_del) ;; *) conf_unlock ;; esac
fi

norm() {
  LC_ALL=C $AWK -v only="${1:-}" -v mode="${2:-}" '
  function validhost(s, parts, i, n) {
    n=split(s,parts,"."); if(length(s)>253 || n<2) return 0;
    for(i=1;i<=n;i++) if(length(parts[i])>63 || parts[i] !~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) return 0;
    return parts[n] !~ /^[0-9]+$/;
  }
  { gsub(/\r/,""); gsub(/^[ \t]+/,""); gsub(/[ \t]+$/,"")
    if ($0=="" || $0 ~ /^[!\[@\/]/ || $0 ~ /##|#@#|#\?#|#\$#/) next
    if (mode=="blacklist" && tolower($0) ~ /^https?:\/\//) {
      if ($0 ~ /[[:space:][:cntrl:]]/) next
      d=$0; sub(/^[^:]+:\/\//,"",d); sub(/[\/?#].*$/,"",d);
      if (d ~ /:/) {
        port=d; sub(/^[^:]*:/,"",port);
        if (port !~ /^[0-9]+$/ || length(port)>5 || port+0<1 || port+0>65535) next;
        sub(/:.*/,"",d);
      }
    } else if ($0 ~ /^\|\|/) {
      if ($0 !~ /^\|\|[A-Za-z0-9._-]+\^(\$important)?$/) next
      d=$0; sub(/^\|\|/,"",d); sub(/\^.*/,"",d)
    } else {
      sub(/#.*/,""); gsub(/[ \t]+$/,""); if ($0=="") next
      n=split($0,a,/[ \t]+/)
      if (n>=2) { if (a[1] !~ /^(0\.0\.0\.0|127\.0\.0\.1|::1?|::)$/) next; d=a[2] } else d=a[1]
      # domainset 格式（AdRules 等）：+.example.com = example.com 及子域；-.开头是排除项，跳过
      if (d ~ /^-/) next
      sub(/^\+\./,"",d)
    }
    d=tolower(d)
    if (mode=="blacklist") { sub(/\.$/,"",d); if(!validhost(d)) next }
    if (d ~ /^(localhost|localhost\.localdomain|local|broadcasthost|0\.0\.0\.0)$/ || d ~ /^ip6-/) next
    if (d !~ /^[a-z0-9_.-]+\.[a-z0-9-]+$/) next
    if (only=="") print d; else if (d==only) matched=1 }
  END { if (only!="" && matched) print only }'
}

# Explicit read-only lookup. Never infer a DNS or network result from a hosts line.
if [ "$1" = check-status ]; then
  [ "$#" = 2 ] || exit 2
  case "$2" in ''|*[!a-zA-Z0-9.-]*) exit 2 ;; esac
  _check=$(printf '%s' "$2" | tr 'A-Z' 'a-z') || exit 2
  [ "${#_check}" -le 253 ] && printf '%s\n' "$_check" | $AWK -F. '
    NF<2 {exit 1} {for(i=1;i<=NF;i++) if(length($i)>63 || $i !~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/) exit 1}' || exit 2
  hosts_domain_status() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || { echo unknown; return; }
    $AWK -v domain="$_check" '
      {sub(/#.*/,""); for(i=2;i<=NF;i++) if(tolower($i)==domain) {
        if($1=="0.0.0.0" || $1=="127.0.0.1" || $1=="::" || $1=="::1") blocked=1; else other=1
      }}
      END {print blocked ? (other ? "mixed" : "blocked") : "absent"}' "$1" 2>/dev/null
  }
  _generated=$(hosts_domain_status "$DATA/hosts.full") || _generated=unknown
  _live=$(hosts_domain_status /system/etc/hosts) || _live=unknown
  _listed=unknown
  if [ -f "$BL" ] && [ ! -L "$BL" ] && [ -r "$BL" ] && _hit=$(norm "$_check" blacklist < "$BL"); then
    if [ "$_hit" = "$_check" ]; then _listed=yes; else _listed=no; fi
  fi
  printf 'domain_check=v1\nblacklist=%s\ngenerated=%s\nlive=%s\nend=1\n' "$_listed" "$_generated" "$_live"
  exit 0
fi

# 白名单文本 → 规范化后的条目（每行一个：普通域名，或 *.example.com 这种通配），build 和 wl_save 共用
wlnorm() {
  $AWK '{ gsub(/\r/,""); gsub(/^[ \t]+/,""); gsub(/[ \t]+$/,"")
    if ($0=="" || $0 ~ /^#/) next
    d=tolower($0)
    if (d ~ /^\*\.[a-z0-9_.-]+$/) { print d; next }
    if (d ~ /^[a-z0-9_.-]+\.[a-z0-9-]+$/) print d }' "$1"
}

TLSK=; WK=
[ -f "$DATA/insecure_tls" ] && { TLSK=-k; WK=--no-check-certificate; }
CURLOPT="--connect-timeout 10 --speed-limit 2048 --speed-time 30 --max-time 900"
fetch() { # url out ：依次尝试 curl(默认) → curl(-4) → curl(DoH) → busybox wget → wget
  u=$1; o=$2
  if [ -n "$CURL" ]; then
    $CURL -fsSL $TLSK $CURLOPT --retry 2 --retry-delay 2 -o "$o" "$u" </dev/null 2>/dev/null && return 0
    $CURL -4 -fsSL $TLSK $CURLOPT -o "$o" "$u" </dev/null 2>/dev/null && return 0
    if $CURL --help all 2>/dev/null | grep -q -- '--doh-url'; then
      $CURL -fsSL $TLSK $CURLOPT --doh-url https://dns.alidns.com/dns-query -o "$o" "$u" </dev/null 2>/dev/null && return 0
    fi
  fi
  if [ -n "$BB" ] && $BB --list 2>/dev/null | grep -qx wget; then $BB wget -q -T 25 $WK -O "$o" "$u" </dev/null 2>/dev/null && return 0; fi
  command -v wget >/dev/null 2>&1 && wget -q -T 25 $WK -O "$o" "$u" </dev/null 2>/dev/null && return 0
  return 1
}
# 拒绝 HTML 错误页 / 过小的文件 / 相比旧规则骤减 80% 以上的文件，避免坏数据覆盖好规则
valid_list() { # file id
  head -c 1024 "$1" | tr -d '\r' | grep -qiE '^[[:space:]]*<(!doctype|html|\?xml|head|body)' && return 1
  n=$(( $(norm < "$1" | wc -l) + 0 )); [ "$n" -ge 10 ] || return 1
  if [ -f "$LISTS/$2.txt" ]; then o=$(( $(norm < "$LISTS/$2.txt" | wc -l) + 0 )); [ "$o" -gt 1000 ] && [ $((n*5)) -lt "$o" ] && return 1; fi
  return 0
}
# ===== 下载线路测速（v2.5 功能，之前迭代中丢了） =====
# probe：并行测各镜像站，把「正常」且非 raw 的主机记进 $DATA/good_hosts；
# urls_for 会优先排这些主机（见下面的 good_hosts 排序段）。
host_of() { u=${1#*://}; printf '%s' "${u%%/*}"; }
remember_good() ( # 主机名；使用子 shell 保留调用者的 trap 和变量
  [ -n "$1" ] || return 0
  [ ! -L "$DATA/good_hosts" ] && [ ! -d "$DATA/good_hosts" ] || return 1
  _rg_dir=$(mktemp -d "$DATA/.remember-good.XXXXXXXX") || return 1
  trap 'rm -f "$_rg_dir/input" "$_rg_dir/filtered" "$_rg_dir/combined" "$_rg_dir/result"; rmdir "$_rg_dir" 2>/dev/null' EXIT
  trap 'exit 1' HUP INT TERM
  if [ -e "$DATA/good_hosts" ] || [ -L "$DATA/good_hosts" ]; then
    cat "$DATA/good_hosts" > "$_rg_dir/input" || return 1
  else
    : > "$_rg_dir/input" || return 1
  fi
  grep -F -v -x -e "$1" "$_rg_dir/input" > "$_rg_dir/filtered"; _rg_rc=$?
  [ "$_rg_rc" -le 1 ] || return 1
  printf '%s\n' "$1" > "$_rg_dir/combined" || return 1
  cat "$_rg_dir/filtered" >> "$_rg_dir/combined" || return 1
  head -n 6 "$_rg_dir/combined" > "$_rg_dir/result" || return 1
  [ -s "$_rg_dir/result" ] || return 1
  mv -f -T "$_rg_dir/result" "$DATA/good_hosts" || return 1
)
probe_one() { # 链接 → 主机|正常/失败|耗时
  _h=$(host_of "$1")
  if [ -n "$CURL" ]; then
    if ! _r=$($CURL -s -o /dev/null -w '%{http_code} %{time_total}' $TLSK --connect-timeout 6 --max-time 8 "$1" 2>/dev/null); then
      echo "$_h|失败|-"; return 0
    fi
    _c=${_r%% *}; _t=${_r#* }
    case "$_c" in 000|'') echo "$_h|失败|-" ;; *) echo "$_h|正常|$_t" ;; esac
  else
    if fetch "$1" /dev/null 2>/dev/null; then echo "$_h|正常|-"; else echo "$_h|失败|-"; fi
  fi
}

# 原始链接 + （GitHub raw 链接）jsDelivr 镜像 + 用户自定义代理前缀
urls_for() { # 空格分隔的原始链接
  for u in $1; do echo "$u"; done
  for u in $1; do
    case "$u" in https://raw.githubusercontent.com/*)
      r=${u#https://raw.githubusercontent.com/}; usr=${r%%/*}; r=${r#*/}; repo=${r%%/*}; r=${r#*/}; br=${r%%/*}; path=${r#*/}
      for h in gcore.jsdelivr.net fastly.jsdelivr.net cdn.jsdelivr.net; do echo "https://$h/gh/$usr/$repo@$br/$path"; done
      [ -f "$DATA/mirrors.txt" ] && grep -v '^#' "$DATA/mirrors.txt" | while read -r pfx; do [ -n "$pfx" ] && echo "${pfx}${u}"; done ;;
    */https://raw.githubusercontent.com/*)
      # 代理包裹的 raw 链接（https://某代理/https://raw.githubusercontent.com/...）：
      # 把内层链接也转成 jsDelivr 镜像，代理站拉不动时自动换路（busybox wget 拉不动部分代理站）
      r=$(printf '%s' "$u" | sed -n 's#.*\(https://raw\.githubusercontent\.com/.*\)$#\1#p')
      if [ -n "$r" ]; then
        rr=${r#https://raw.githubusercontent.com/}; usr=${rr%%/*}; rr=${rr#*/}; repo=${rr%%/*}; rr=${rr#*/}; br=${rr%%/*}; path=${rr#*/}
        for h in gcore.jsdelivr.net fastly.jsdelivr.net; do echo "https://$h/gh/$usr/$repo@$br/$path"; done
      fi ;;
    esac
  done | good_first
}

# 把「测试下载线路」记下的主机排到最前（v2.5 行为）：
# good_hosts 里的是上次实测能连通、最快的镜像，优先尝试能明显减少等待。
good_first() {
  if [ -s "$DATA/good_hosts" ] && [ -n "$AWK" ]; then
    $AWK -v GF="$DATA/good_hosts" '
      BEGIN { while ((getline l < GF) > 0) if (l != "") good[l] = 1 }
      { h = $0; sub(/^[a-z]+:\/\//, "", h); sub(/\/.*/, "", h);
        print ((h in good) ? 0 : 1) " " $0 }' 2>/dev/null | sort -s -k1,1n | cut -d' ' -f2-
  else
    cat
  fi
}

write_hosts() {
  [ -s "$1" ] || { echo "hosts 输入不存在或为空: $1" >&2; return 1; }
  [ ! -L "$HOSTS" ] && { [ ! -e "$HOSTS" ] || [ -f "$HOSTS" ]; } || { echo 'hosts 目标不是普通文件，未写入' >&2; return 1; }
  # 内容完全相同且目标是安全的自有普通文件时，不应无谓替换 inode：
  # 现有 bind 可能仍引用它。不同内容仍走原子替换，不原地截断。
  if [ -f "$HOSTS" ] && [ -r "$HOSTS" ] &&
     [ "$(stat -c '%u:%a:%h' "$HOSTS" 2>/dev/null)" = '0:644:1' ] && cmp -s "$1" "$HOSTS"; then
    return 0
  fi
  # 不原地截断：旧 inode 可能仍被本模块或其他模块 bind 引用。
  _hosts_tmp=$HOSTS.tmp.$$
  [ ! -e "$_hosts_tmp" ] && [ ! -L "$_hosts_tmp" ] || return 1
  (umask 077; set -C; cat "$1" > "$_hosts_tmp") 2>/dev/null || return 1
  chmod 644 "$_hosts_tmp" || { rm -f "$_hosts_tmp"; return 1; }
  chcon u:object_r:system_file:s0 "$_hosts_tmp" 2>/dev/null
  mv -fT "$_hosts_tmp" "$HOSTS" || { rm -f "$_hosts_tmp"; return 1; }
  [ -f "$HOSTS" ] && [ ! -L "$HOSTS" ] || { echo 'hosts 目标状态发生变化' >&2; return 1; }
  return 0
}
write_clean_hosts() {
  _clean=$DATA/hosts.clean; _clean_tmp=$DATA/hosts.clean.tmp.$$
  [ ! -d "$_clean" ] && [ ! -L "$_clean" ] && [ ! -e "$_clean_tmp" ] && [ ! -L "$_clean_tmp" ] || return 1
  (umask 077; set -C; printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' > "$_clean_tmp") || return 1
  chmod 644 "$_clean_tmp" && mv -f "$_clean_tmp" "$_clean" || { rm -f "$_clean_tmp"; return 1; }
  [ -f "$_clean" ] && [ ! -L "$_clean" ]
}

# 低检测模式：不挂载 hosts，域名拦截停用；路径锁定、开屏跳过、规则与名单保留。
# 标记存在时 mount_now / boot-hosts / guard 看门狗都不再挂载 hosts。
low_detect_on() { [ -f "$DATA/lowdetect" ] && [ ! -L "$DATA/lowdetect" ]; }
low_detect_prepare() {
  # 让管理器下次开机读到的是干净 hosts，避免又把完整规则挂回来。
  write_clean_hosts || return 1
  write_hosts "$DATA/hosts.clean" || return 1
  return 0
}

flush_dns() {
  [ "${ADB_UPGRADE_RULES:-0}" != 1 ] || return 0
  # 三层清理，让规则改完立刻生效，不用重启目标 App：
  # 1) netd 的解析缓存
  ndc resolver flushdefaultif >/dev/null 2>&1
  ndc resolver clearnetdns 0 >/dev/null 2>&1
  # 2) 新版 Android 用 cmd netd / dnsresolver（不同 ROM 命令名不一样，能跑就跑）
  cmd netd resolver flushdefaultif >/dev/null 2>&1
  # 不用飞行模式开关：会断网几秒，容易被误认为手机出问题。
  # 已建立的连接在 App 重新请求时会走新解析，不处理也不影响绝大多数场景。
  return 0
}

# 不根据内容、路径或 overlay 的 source 名猜测归属。挂载表不可读或格式
# 不完整也视为未知。此检查与 mount 并非原子操作，不能约束其他 root 模块。
mount_clear() {
  [ ! -L /system/etc ] && [ ! -L /system/etc/hosts ] || {
    echo 'hosts 路径包含符号链接，挂载归属未知' >&2; return 1;
  }
  [ -r /proc/self/mountinfo ] || { echo '挂载信息不可读，操作未执行' >&2; return 1; }
  $AWK '
    NF < 10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+:[0-9]+$/ { bad=1; next }
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) bad=1
      if($5=="/") root=1
      if($5=="/system/etc/hosts") conflict=1
      # /system 或 /system/etc 上的 overlay 可能是 KSU 元模块（meta-overlayfs 源 KSU、
      # Mountify 源 overlay/KSU）为了其它模块建立的父挂载。它不归我们所有、也绝不能卸载；
      # 但允许在其上绑定本模块 hosts，否则 KSU 下所有挂载/更新都会被误判成“归属未知”。
      # 其它来源的 overlay 仍按未知冲突拒绝（外部挂载安全边界不变）。
      if($5=="/system/etc" || ($5=="/system" && $(sep+1)=="overlay")) {
        if(!($(sep+1)=="overlay" && ($(sep+2)=="KSU" || $(sep+2)=="overlay" || $(sep+2)=="APatch" || $(sep+2)=="magisk"))) conflict=1
      }
    }
    END { if(bad || !root) exit 2; if(conflict) exit 1 }' /proc/self/mountinfo
  _mc=$?
  [ "$_mc" = 0 ] && return 0
  echo 'hosts 或 /system/etc 挂载归属未知，未修改挂载；请检查或重启' >&2
  return 1
}

# Authorizes disk staging only. Never use this as permission to change a mount.
manager_hosts_can_stage() {
  module_hosts_path_valid && [ ! -L /system/etc ] && [ -f /system/etc/hosts ] && [ ! -L /system/etc/hosts ] &&
    [ -f "$HOSTS" ] && [ ! -L "$HOSTS" ] && [ -r /proc/self/mountinfo ] || return 1
  _ks_stage=$($AWK '
    NF<10 || $1!~/^[0-9]+$/ || $2!~/^[0-9]+$/ || $3!~/^[0-9]+:[0-9]+$/ {bad=1; next}
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) {bad=1;next}
      if($5=="/") root=1
      if($5=="/system/etc" || ($5=="/system" && $(sep+1)=="overlay")) {
        if(!($(sep+1)=="overlay" && ($(sep+2)=="KSU" || $(sep+2)=="overlay" || $(sep+2)=="APatch" || $(sep+2)=="magisk"))) parent=1
      }
      if($5=="/system/etc/hosts") {n++; src=$4; ro=($6 ~ /^ro(,|$)/)} }
    END {
      if(bad || !root || parent || n!=1 || !ro) exit 1
      if(src=="/adb/modules/ksu_adblock/system/etc/hosts" || src=="/data/adb/modules/ksu_adblock/system/etc/hosts") print "current"
      else if(src=="/adb/modules/ksu_adblock/system/etc/hosts//deleted" || src=="/data/adb/modules/ksu_adblock/system/etc/hosts//deleted") print "deleted"
      else exit 1
    }' /proc/self/mountinfo) || return 1
  _ks_disk=$(stat -c '%d:%i' "$HOSTS" 2>/dev/null) && _ks_live=$(stat -c '%d:%i:%h' /system/etc/hosts 2>/dev/null) || return 1
  case "$_ks_stage" in
    current) [ "${_ks_live%:*}" = "$_ks_disk" ] && [ "${_ks_live##*:}" = 1 ] ;;
    deleted) [ "${_ks_live%:*}" != "$_ks_disk" ] && [ "${_ks_live##*:}" = 0 ] ;;
    *) return 1 ;;
  esac
}

module_hosts_path_valid() {
  [ "$HOSTS" = "$MODDIR/system/etc/hosts" ] && [ -d "$MODDIR/system/etc" ] &&
    [ ! -L "$MODDIR/system" ] && [ ! -L "$MODDIR/system/etc" ] &&
    [ "$(readlink -f "$MODDIR/system/etc" 2>/dev/null)" = "$MODDIR/system/etc" ]
}

# 仅当 /system/etc/hosts 上恰好有、且只有一个由本模块文件做的 bind 挂载时，
# 输出该挂载源路径并返回 0；否则失败。这用于安全地卸载「我们自己的」挂载，
# 使启用/关闭/暂停可以真正生效，而不是把它误判成未知挂载后一律拒绝。
own_hosts_mount_source() {
  module_hosts_path_valid && [ ! -L /system/etc ] && [ ! -L /system/etc/hosts ] &&
    [ -r /proc/self/mountinfo ] || return 1
  $AWK -v modhosts="$HOSTS" \
       -v aliashosts="/adb/modules/ksu_adblock/system/etc/hosts" \
       -v deleted_hosts="/adb/modules/ksu_adblock/system/etc/hosts//deleted" \
       -v data_deleted_hosts="/data/adb/modules/ksu_adblock/system/etc/hosts//deleted" '
    NF<10 || $1!~/^[0-9]+$/ || $2!~/^[0-9]+$/ || $3!~/^[0-9]+:[0-9]+$/ {bad=1; next}
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) {bad=1;next}
      if($5=="/") root=1
      if($5=="/system/etc" || ($5=="/system" && $(sep+1)=="overlay")) {
        if(!($(sep+1)=="overlay" && ($(sep+2)=="KSU" || $(sep+2)=="overlay" || $(sep+2)=="APatch" || $(sep+2)=="magisk"))) parent=1
      }
      if($5=="/system/etc/hosts") {n++; src=$4} }
    END {
      if(bad || !root || parent || n!=1) exit 1
      if(src==modhosts || src==aliashosts || src==deleted_hosts || src==data_deleted_hosts) print src
      else exit 1
    }' /proc/self/mountinfo
}

# 内容即归属的有限放宽：当 /system/etc/hosts 的内容与模块完整规则完全一致时，
# 说明当前生效的就是本模块规则（不管它挂在 bind 还是 overlay/magic mount 上层）。
# 此时卸载是安全的——卸载后 write_hosts 会立即把干净内容写回，不会留下空白。
# 内容不一致时仍严格拒绝，避免误动其它模块。
hosts_content_owned() {
  [ -f "$DATA/hosts.full" ] && [ ! -L "$DATA/hosts.full" ] && [ -r "$DATA/hosts.full" ] &&
    [ -f /system/etc/hosts ] && [ ! -L /system/etc/hosts ] && [ -r /system/etc/hosts ] &&
    module_hosts_path_valid || return 1
  cmp -s "$DATA/hosts.full" /system/etc/hosts
}

# 写 hosts 前把「本模块自己的」bind 挂载卸掉，写完后由调用方重新挂载。
# 自有挂载（按路径）或内容与完整规则一致的挂载（按内容）才会卸载；
# 其他挂载一律保持原样并失败。
mount_clear_or_own() {
  if mount_clear 2>/dev/null; then return 0; fi
  _owned=0
  if own_hosts_mount_source >/dev/null 2>&1; then _owned=1
  elif hosts_content_owned; then _owned=1
  fi
  [ "$_owned" = 1 ] || {
    echo 'hosts 或 /system/etc 挂载归属未知，未修改挂载；请检查或重启' >&2; return 1; }
  umount /system/etc/hosts 2>/dev/null || umount -l /system/etc/hosts 2>/dev/null || {
    echo '卸载挂载失败，未修改挂载；请检查或重启' >&2; return 1; }
  if grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null; then
    echo '自有挂载卸载未确认，未继续' >&2; return 1
  fi
  return 0
}

boot_off_status() {
  _off=$DATA/hosts.off-next-boot
  if [ -L "$_off" ] || { [ -e "$_off" ] && { [ ! -f "$_off" ] || [ -s "$_off" ]; }; }; then echo unknown
  elif [ -f "$_off" ]; then echo 1
  else echo 0; fi
}

# No mount is changed here: this only recognizes a byte-identical view through
# an existing exact hosts mount in the current namespace. It does not prove
# ownership, other namespaces, DNS cache state, or eventual network behavior.
mount_view_matches() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] &&
    [ -f /system/etc/hosts ] && [ ! -L /system/etc/hosts ] && [ -r /system/etc/hosts ] &&
    [ ! -L /system/etc ] && [ -r /proc/self/mountinfo ] || return 1
  $AWK '
    NF < 10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+:[0-9]+$/ { bad=1; next }
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) bad=1
      if($5=="/") root=1
      if($5=="/system/etc/hosts") hosts=1
    }
    END {if(bad || !root || !hosts) exit 1}' /proc/self/mountinfo || return 1
  cmp -s "$1" /system/etc/hosts
}

# 挂载兼容回退：只用于 bind 明确失败、且 /system/etc 没有任何现有挂载时。
# 不卸载、不覆盖任何现有挂载；若已存在挂载或 overlay 内核模块不可用，直接失败。
# 主要面向 Mountify / 原版 KSU 下 bind 被拒、但允许 overlay 的环境。
mount_fallback_overlay() {
  [ ! -e "$DATA/ov" ] && [ ! -L "$DATA/ov" ] || return 1
  [ ! -L /system/etc ] && [ ! -L /system/etc/hosts ] && [ -r /proc/self/mountinfo ] || return 1
  $AWK '
    NF<10 || $1!~/^[0-9]+$/ || $2!~/^[0-9]+$/ || $3!~/^[0-9]+:[0-9]+$/ {bad=1; next}
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) {bad=1;next}
      if($5=="/") root=1
      if($5=="/system/etc" || $5=="/system/etc/hosts" || ($5=="/system" && $(sep+1)=="overlay")) conflict=1 }
    END { if(bad || !root || conflict) exit 1 }' /proc/self/mountinfo || return 1
  grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null && return 1
  mkdir -p "$DATA/ov/upper" "$DATA/ov/work" 2>/dev/null || return 1
  cat "$HOSTS" > "$DATA/ov/upper/hosts" 2>/dev/null &&
    chmod 644 "$DATA/ov/upper/hosts" 2>/dev/null &&
    chcon u:object_r:system_file:s0 "$DATA/ov/upper/hosts" 2>/dev/null || return 1
  if mount -t overlay -o "lowerdir=/system/etc,upperdir=$DATA/ov/upper,workdir=$DATA/ov/work" \
       ksu_hosts /system/etc 2>/dev/null; then
    mount_view_matches "$HOSTS" || return 1
    flush_dns; echo 'hosts-overlay-fallback=1'; return 0
  fi
  return 1
}

hosts_source_valid() {
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
  _hmeta=$(stat -c '%u:%a:%h:%s' "$1" 2>/dev/null) || return 1
  case "$_hmeta" in 0:[0-7][0145][0145]:1:*) ;; *) return 1 ;; esac
  _hsize=${_hmeta##*:}
  case "$_hsize" in ''|*[!0-9]*|?????????*) return 1 ;; esac
  [ "$_hsize" -gt 0 ] && [ "$_hsize" -le 67108864 ] &&
    [ "$(head -n 1 "$1" 2>/dev/null)" = '# ksu_adblock' ]
}

# 挂载 hosts：仅在目标没有任何现有挂载时创建 bind。
mount_now() {
  # Always serialize the final check and apply with pause, disable and rollback.
  # Rule generation alone never takes the state lock.
  state_lock || return 1
  if [ -L "$DATA/disabled" ] || { [ -e "$DATA/disabled" ] && [ ! -f "$DATA/disabled" ]; }; then
    echo '禁用标记状态未知，未更改挂载' >&2; return 1
  fi
  if [ -f "$DATA/disabled" ]; then
    # 关闭状态下允许卸载自有挂载；否则仅检查。
    mount_clear 2>/dev/null || mount_clear_or_own
    return $?
  fi
  if low_detect_on; then
    # 低检测模式：不创建任何 hosts 挂载；先卸掉自有挂载，再把模块文件恢复为干净模板。
    mount_clear_or_own 2>/dev/null || {
      echo '低检测模式：现有 hosts 挂载归属未知，未修改挂载' >&2; return 1; }
    low_detect_prepare || return 1
    flush_dns
    echo 'low-detect=1'
    return 0
  fi
  # 安装脚本里重新生成规则时（ADB_NO_MOUNT=1）只更新文件、不动挂载：重启后开机脚本会按新规则挂上。
  # 安装过程中卸了挂不回去，手机会在重启前处于「没有拦截」的状态，不值得冒险
  [ "${ADB_NO_MOUNT:-0}" = 1 ] && return 0
  for _mh_flag in paused suspended; do
    if [ -L "$DATA/$_mh_flag" ] || { [ -e "$DATA/$_mh_flag" ] && [ ! -f "$DATA/$_mh_flag" ]; }; then
      echo '暂停标记状态未知，未判断挂载结果' >&2; return 1
    fi
  done
  if [ -f "$DATA/suspended" ] && [ "${ADB_UNSUSPENDING:-0}:$1" != 1:resume-full ]; then
    echo '当前处于定时暂停，未挂载' >&2; return 1
  fi
  # The candidate can change only under build.lock; never use it as a new bind source.
  _mh_release_build=0
  if [ "$BUILD_LOCKED" != 1 ]; then build_lock nowait || return 1; _mh_release_build=1; fi
  mount_commit "$1"
  _mh_rc=$?
  [ "$_mh_release_build" != 1 ] || build_unlock || return 1
  return "$_mh_rc"
}

mount_commit() {
  if [ "$1" != resume-full ] && [ -f "$DATA/paused" ]; then
    _src=$DATA/hosts.clean
    printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' | cmp -s "$_src" - || return 1
  elif [ -e "$DATA/hosts.full" ] || [ -L "$DATA/hosts.full" ]; then
    _src=$DATA/hosts.full
    hosts_source_valid "$_src" || return 1
  else
    _src=$HOSTS
    hosts_source_valid "$_src" || return 1
  fi
  [ -f "$_src" ] && [ ! -L "$_src" ] && [ -r "$_src" ] && [ -s "$_src" ] || { echo '挂载源状态未知' >&2; return 1; }
  if mount_view_matches "$_src"; then
    # As in the older releases, retry resolver cache flushing without
    # disturbing a matching mount. This is best-effort, not DNS verification.
    flush_dns
    echo 'hosts-visible-matches=1'
    return 0
  fi
  # 表无法解析时即使内容相同也不能判断环境。
  # 已有本模块自己的挂载（更新前的那份规则/旧 inode）时，mount_clear 会因“已有挂载”
  # 失败；必须再走 mount_clear_or_own 只卸自己的挂载，否则第二次起永远换不上新规则，
  # 用户看到的就是“下载全量规则/黑名单更新后挂载失败、规则仍用旧的”。
  if ! mount_clear 2>/dev/null; then
    # 只处理「本模块旧 inode」的挂载：写新 hosts 后旧 bind 的源路径会变成 //deleted，
    # 这时卸载并重挂才能让新规则/黑名单立刻生效。管理器当前仍指向现文件的自有挂载
    # （源路径无 //deleted）不在这里动，沿用暂存到下次开机的保守路径。
    _mc_src=$(own_hosts_mount_source 2>/dev/null) || _mc_src=
    case "$_mc_src" in
      *//deleted) mount_clear_or_own 2>/dev/null || {
          echo '旧挂载卸载未确认，未替换现有挂载' >&2; return 1; } ;;
      *) echo '挂载归属未知，未替换现有挂载' >&2
         if [ "$_src" = "$DATA/hosts.full" ] && [ "$(boot_off_status)" = 0 ] && manager_hosts_can_stage &&
            write_hosts "$_src" && cmp -s "$_src" "$HOSTS"; then
           echo 'hosts-staged-for-reboot=1'
         fi
         return 1 ;;
    esac
  fi
  # 内容不同时才更换文件；未知挂载保持原样。
  if ! cmp -s "$_src" "$HOSTS"; then
    mount_clear_or_own || return 1
    if [ "$_src" != "$HOSTS" ]; then write_hosts "$_src" || return 1; fi
  fi
  if mount -o bind "$HOSTS" /system/etc/hosts 2>/dev/null; then
    if mount_view_matches "$HOSTS"; then
      flush_dns; echo 'hosts-visible-matches=1'; return 0
    fi
    # bind 已执行但回读未确认：不再叠加 overlay，避免双层挂载。
    return 1
  fi
  mount_fallback_overlay
}

# 重建锁及临时文件管理。
# Only delete names produced by this build; unknown entries prevent rmdir.
build_work_cleanup() {
  while IFS= read -r _bw_id; do
    case "$_bw_id" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    rm -f "$t.s.$_bw_id" "$t.s.$_bw_id.n" "$t.n.$_bw_id" || return 1
  done < "$_build_work/ids"
  for _bw_suffix in all dom dom.2 dom.3 wl wl.raw wl.all wl.def wl.def2 wl.def.m wl.vdef wl.auto wl.manual wl.disabled wl.default wl.user fin fin3 fb2 fb3 hosts hosts.clean2 srcs srcs.prev pick mustkeep black; do
    rm -f "$t.$_bw_suffix" || return 1
  done
  rm -f "$_mid" "$_mid.raw" "$_build_work/ids" || return 1
  rmdir "$_build_work"
}
# 重建锁：自动更新、应用监控学习、界面操作都可能触发重建。
# 后来的等前一个结束（最多约 60 秒）。不能凭 PID 或空记录猜测锁已失效：
# 创建者可能正好被暂停，检查后删除还会误删新持有者的锁。
build() {
  [ "${SOURCE_CONFIG_UNKNOWN:-0}" != 1 ] || return 1
  build_lock || return 1
  # Keep source switches stable until publication; a concurrent toggle must
  # not be silently overwritten by a build using the old source selection.
  if ! conf_lock; then build_unlock; return 1; fi
  BUILD_CONF_LOCKED=1
  if [ -n "${UPDATE_CFG_COPY:-}" ] && ! cmp -s "$UPDATE_CFG_COPY" "$CONF"; then
    echo '下载期间规则源配置已改变，保留上一份完整规则；请重新更新' >&2
    build_unlock; return 1
  fi
  build_targets_init || { echo '规则目标状态未知，未生成，请人工核查' >&2; build_unlock; return 1; }
  wl_pending && { echo '白名单事务未完成，拒绝生成规则，请人工核查' >&2; build_unlock; return 1; }
  if [ -L "$DATA/.srcs.prev" ] || { [ -e "$DATA/.srcs.prev" ] && [ ! -f "$DATA/.srcs.prev" ]; }; then
    echo '规则源历史状态未知，未生成' >&2; build_unlock; return 1
  fi
  BUILD_SRC_STATE=$(build_target_state "$DATA/.srcs.prev") || { echo '规则源历史状态未知，未生成' >&2; build_unlock; return 1; }
  # 白名单初始化统一在脚本入口做（含「不覆盖用户内容」的保护），这里不再重复补
  # 10007 官方的例外域名作为「独立白名单层」，不写进用户 wl.txt，
  # 这样用户在界面清空白名单不会被强制恢复。是否生效跟着 ling10007 源走。
  _except="$MODDIR/rules/ling10007_except.txt"
  [ -f "$_except" ] || _except=""
  # Private, unique work area; never reuse or remove an earlier work area.
  _build_work=$(umask 077; mktemp -d "$DATA/.build-work.XXXXXXXX") || { build_unlock; return 1; }
  if [ -L "$_build_work" ] || [ ! -d "$_build_work" ] || [ "$(stat -c '%u:%a' "$_build_work" 2>/dev/null)" != 0:700 ]; then
    echo '规则临时目录不可信，已保留现场' >&2; build_unlock; return 1
  fi
  t=$_build_work/build
  _mid=$_build_work/whitelist.mid
  : > "$_build_work/ids" || { build_unlock; return 1; }
  printf '# ksu_adblock\n127.0.0.1 localhost\n::1 localhost ip6-localhost\n' > $t.hosts
  if [ ! -f $DATA/disabled ]; then
    # 护栏要比较「这次 build 之前」的源开关数 vs 现在。
    # 必须先读到变量再更新记录文件 —— 之前先覆盖再读，比较的永远是同一份，护栏形同虚设。
    _SRCN_BEFORE=0
    if [ "$BUILD_SRC_STATE" != absent ]; then
      _SRCN_BEFORE=$(grep -c '|1|' "$DATA/.srcs.prev" 2>/dev/null); _hist_rc=$?
      [ "$_hist_rc" -le 1 ] || { echo '规则源历史不可读取，未发布规则' >&2; build_unlock; return 1; }
      case "$_SRCN_BEFORE" in ''|*[!0-9]*) echo '规则源历史不可确认' >&2; build_unlock; return 1 ;; esac
    fi
    (umask 077; grep '|1|' "$CONF" > "$t.srcs.prev" 2>/dev/null); _hist_rc=$?
    [ "$_hist_rc" -le 1 ] || { echo '规则源配置不可读取，未发布规则' >&2; build_unlock; return 1; }
    : > "$_mid.raw"
    CAP=$(cat $DATA/cap 2>/dev/null); case "$CAP" in ''|*[!0-9]*) CAP=200000 ;; esac
    # 先把所有启用的源拼起来，统一去重后再按上限截断。
    # 不再"按源整块截断"——anti-AD 一个源就有 11 万条，会把后面的源全挤掉。
    # 截断时按域名排序取前 CAP 条，保证每个源都能贡献一部分。
    : > $t.srcs
    while IFS='|' read -r id en name url; do
      case "$id" in ''|'#'*) continue;; esac
      case "$id" in [A-Za-z0-9]* ) : ;; *) echo '规则源 ID 无效' >&2; build_unlock; return 1 ;; esac
      case "$id" in *[!A-Za-z0-9_-]*|?????????????????????????????????????????????????????????????????*) echo '规则源 ID 无效' >&2; build_unlock; return 1 ;; esac
      [ "$en" = 1 ] || continue
      printf '%s\n' "$id" >> "$_build_work/ids" || { build_unlock; return 1; }
      # 本地内置源优先：按 builtin: 里写的相对路径找，其次 rules/<id>.txt，最后下载缓存。
      # 之前只找 rules/<id>.txt，导致 httpdns.list / force_block 这类带后缀的内置源永远加载不到。
      _builtin=""
      case "$url" in builtin:*) _builtin=${url#builtin:} ;; esac
      if [ -n "$_builtin" ]; then
        case "$_builtin" in /*|*..*|*[!A-Za-z0-9_./-]*) echo '内置来源路径无效' >&2; build_unlock; return 1 ;; esac
      fi
      f=""
      if [ -n "$_builtin" ] && [ -f "$MODDIR/$_builtin" ]; then
        f=$MODDIR/$_builtin
      elif [ -f "$MODDIR/rules/$id.txt" ]; then
        f=$MODDIR/rules/$id.txt
      elif [ -f "$LISTS/$id.txt" ]; then
        f=$LISTS/$id.txt
      fi
      if [ -z "$f" ] || [ ! -f "$f" ]; then
        if [ "$BUILD_REPLACE_LEGACY" = 1 ] || { [ "${ADB_UPGRADE_RULES:-0}" = 1 ] && [ "$BUILD_FULL_STATE" != absent ] && grep -q '^0\.0\.0\.0 ' "$DATA/hosts.full"; }; then
          echo "升级离线来源缺失：$id；保留上一次完整规则" >&2
          build_work_cleanup; build_unlock; return 1
        fi
        continue
      fi
      [ ! -L "$f" ] && [ -r "$f" ] || { echo '规则来源状态未知，未发布规则' >&2; build_unlock; return 1; }
      # 源解析缓存：norm+sort 是每个源最重的固定开销（tr+awk+sort 扫全文件）。
      # 源文件没变（大小 + mtime 相同）就复用上次结果，切开关时只变配置、不重解析。
      _ck=$DATA/cache/$id
      _sg=$(stat -c "%d_%i_%s_%Y_%Z" "$f" 2>/dev/null)
      _cache_ok=1
      case "$_sg" in *[!0-9_]*|_*|*_|'') _cache_ok=0 ;; *_*_*_*_*) : ;; *) _cache_ok=0 ;; esac
      if [ -L "$DATA/cache" ] || { [ -e "$DATA/cache" ] && [ ! -d "$DATA/cache" ]; } || [ -L "$_ck.txt" ] || [ -L "$_ck.sig" ]; then _cache_ok=0; fi
      for _cache_file in "$_ck.txt" "$_ck.sig"; do
        if [ -e "$_cache_file" ] && { [ ! -f "$_cache_file" ] || [ "$(stat -c '%u:%h' "$_cache_file" 2>/dev/null)" != 0:1 ]; }; then _cache_ok=0; fi
      done
      normalize_source() {
        if ! norm < "$f" > "$t.n.$id" || ! sort -u "$t.n.$id" > "$t.s.$id"; then
          echo '规则来源读取或规范化失败，未发布规则' >&2; return 1
        fi
      }
      if [ "$_cache_ok" = 1 ] && [ -s "$_ck.txt" ] && [ "$(cat "$_ck.sig" 2>/dev/null)" = "$_sg" ]; then
        cp "$_ck.txt" "$t.s.$id" 2>/dev/null || { normalize_source || { build_unlock; return 1; }; }
      else
        normalize_source || { build_unlock; return 1; }
        if [ "$_cache_ok" = 1 ]; then
          mkdir -p "$DATA/cache" 2>/dev/null
          # Never overwrite an existing or unrecognized cache object. A stale
          # cache is bypassed; an exclusive new cache is only an optimization.
          if [ -s "$t.s.$id" ] && [ ! -e "$_ck.txt" ] && [ ! -L "$_ck.txt" ] && [ ! -e "$_ck.sig" ] && [ ! -L "$_ck.sig" ]; then
            (umask 077; set -C; cat "$t.s.$id" > "$_ck.txt") 2>/dev/null &&
              (umask 077; set -C; printf '%s\n' "$_sg" > "$_ck.sig") 2>/dev/null || :
          fi
        fi
      fi
      # 10007 的 except 表是「给 10007 自己的规则做减法」，不是全局白名单。
      # 以前它被并进全局白名单层，导致 builtin / anti-AD 等源里的同域名全被放行
      #（ad.doubleclick.net、mmstat.com 等 26 个广告域名连黑名单都压不过）。
      # 正确做法：只在该源启用时，对它「自己已解析出的域名表」做差集。
      case "$id" in
        ling10007|ling10007_reward)
          if [ -n "$_except" ] && [ -f "$_except" ]; then
            if ! $AWK -v E="$_except" '
                BEGIN{
                  while ((rc = (getline l < E)) > 0) {
                    sub(/^[ \t]+/,"",l); sub(/[ \t]+$/,"",l)
                    if (l=="" || l ~ /^#/) continue
                    e[tolower(l)] = 1
                  }
                  if (rc < 0) exit 1
                }
                {
                  d = $0
                  hit = (d in e)
                  if (!hit) {
                    n = split(d, a, ".")
                    for (i = 2; i <= n; i++) {
                      pp = a[i]
                      for (j = i+1; j <= n; j++) pp = pp "." a[j]
                      if (pp in e) { hit = 1; break }
                    }
                  }
                  if (!hit) print d
                }' "$t.s.$id" > "$t.s.$id.n" 2>/dev/null; then
              echo '规则源例外读取失败，未发布规则' >&2; build_unlock; return 1
            fi
            [ -f "$t.s.$id" ] && [ ! -L "$t.s.$id" ] && mv -f "$t.s.$id.n" "$t.s.$id" || { echo '规则源例外写入失败，未发布规则' >&2; build_unlock; return 1; }
          fi
          ;;
      esac
      [ -s "$t.s.$id" ] && printf '%s\n' "$id" >> $t.srcs
      # 两条独立数据流，不能混（v3.9.71/72 就是混在 $t.all 里来回顶）：
      #   $t.all ← except 过滤后的域名表（喂最终 $t.dom，让 10007 差集真正生效）
      # （$t.all 已不再作为中间汇总，直接由 $t.srcs + $t.s.* 组装，省一次 17 万条写盘）
      # @@||domain^ 例外：就地从这个源抽出来，不再把整个源文件再 cat 一遍。
      # 以前每个源都要写两遍（$t.all + $t.raw），17 万条就是多写 4MB，
      # 真机 f2fs 上这一步要几百毫秒。
      $AWK '{ if (match($0,/^[ \t]*@@\|\|([A-Za-z0-9._-]+)\^/)) { d = substr($0, RSTART+4); sub(/\^.*/,"",d); print tolower(d) } }' "$f" 2>/dev/null >> "$_mid.raw" || { echo '规则来源读取失败，未发布规则' >&2; build_unlock; return 1; }
    done < "$CONF"
    # 用户级文件在下面组装 $t.dom 时单独读取，不再重复写入 $t.all
    for f in "$DATA"/local/*.txt /sdcard/AdBlock/*.txt; do
      [ -f "$f" ] || continue
      # 用户本地文件里的 @@ 也生效（量小，直接抽）
      $AWK '{ if (match($0,/^[ \t]*@@\|\|([A-Za-z0-9._-]+)\^/)) { d = substr($0, RSTART+4); sub(/\^.*/,"",d); print tolower(d) } }' "$f" 2>/dev/null >> "$_mid.raw"
    done
    # Adblock 语法的 @@||domain^ 例外：当作白名单，优先级高于拦截。
    # 以前是全量扫 $t.raw（把 17 万行重读一遍），现在拼源时已经就地抽好，这里只合并。
    sort -u "$_mid.raw" > "$_mid" 2>/dev/null || : > "$_mid"
    # $t.all 里「源」的部分已经是 norm+sort 过的纯域名（见上面每源 $t.s.$id），
    # 只有用户级文件是原始 hosts 格式。以前对整体再 norm 一次 = 17 万条再扫一遍 tr+awk。
    # 现在只把用户级文件单独 norm 后合并。
    # Keep the explicit blacklist independent of subscription parsing. If it
    # cannot be read, preserve the previous rules instead of silently dropping it.
    if [ ! -f "$BL" ] || [ -L "$BL" ] || ! norm '' blacklist < "$BL" > "$t.black"; then
      echo '黑名单读取失败，保留上一次的规则' >&2; build_work_cleanup; build_unlock; return 1
    fi
    {
      # 源部分：已是纯域名，只需去重
      if [ -s $t.srcs ]; then
        while IFS= read -r _sid; do
          [ -f "$t.s.$_sid" ] && cat "$t.s.$_sid"
        done < $t.srcs
      fi
      # 用户级部分：原始格式，需要 norm
      cat "$t.black"
      { cat "$DATA/learned.txt" 2>/dev/null;
        for _f in "$DATA"/local/*.txt /sdcard/AdBlock/*.txt; do [ -f "$_f" ] && cat "$_f" 2>/dev/null; done
      } | norm 2>/dev/null
    } | sort -u > $t.dom
    # 去重后按上限截断：按源轮流取（round-robin），每个源都能分到份额
    _total=$(wc -l < $t.dom | tr -d ' ')
    if [ "${_total:-0}" -gt "$CAP" ]; then
      $AWK -v cap="$CAP" -v list="$t.srcs" '
        BEGIN {
          while ((getline line < list) > 0) { if (line != "") order[++n] = line }
          close(list)
          # 原来这里还有个循环给 f 赋值但从未使用（且拼法是 list.s.id，实际应为 list 的
          # 兄弟文件 $t.s.<id>），纯死代码，删掉避免误导
        }
        {
          fn = FILENAME
          sub(/^.*\.s\./, "", fn)
          if ($0 in seen) next
          seen[$0] = 1
          arr[fn, ++cnt[fn]] = $0
        }
        END {
          got = 0; r = 1
          while (got < cap) {
            moved = 0
            for (i = 1; i <= n; i++) {
              if (got >= cap) break
              id = order[i]
              if (r <= cnt[id]) { print arr[id, r]; got++; moved = 1 }
            }
            if (!moved) break
            r++
          }
        }' $(cat $t.srcs | sed "s#^#$t.s.#") > $t.pick 2>/dev/null
      if [ -s $t.pick ]; then
        sort -u $t.pick > $t.dom.2 && mv $t.dom.2 $t.dom
      else
        head -n "$CAP" $t.dom > $t.dom.2 && mv $t.dom.2 $t.dom
      fi
      rm -f $t.pick
      # 用户级规则（黑名单 / 学习结果 / 本地文件）不能被截断丢掉：
      # round-robin 只从「规则源」里挑，它们不属于任何源，超限时会被整体丢弃。
      # 这里把它们补回来（它们通常只有几百条，对总量影响很小）。
      _keep=$t.mustkeep
      : > "$_keep"
      { cat "$t.black"; cat "$DATA/learned.txt" 2>/dev/null;
        for _f in "$DATA"/local/*.txt /sdcard/AdBlock/*.txt; do [ -f "$_f" ] && cat "$_f" 2>/dev/null; done
      } | norm 2>/dev/null | sort -u > "$_keep"
      if [ -s "$_keep" ]; then
        cat "$_keep" $t.dom | sort -u > $t.dom.3 && mv $t.dom.3 $t.dom
        echo "已补回用户规则 $(wc -l < "$_keep" | tr -d ' ' || echo 0) 条（黑名单/学习/本地，不受上限影响）" >&2
      fi
      rm -f "$_keep"
      echo "去重后 $_total 条，超过上限 $CAP，已各源轮流保留" >&2
    fi
    # Keep the source list and per-source files until successful publication.
    # 白名单三层：用户 wl + 规则源里 @@ 例外 + （10007 源启用时）10007 官方例外
    # ---- 白名单分两层 ----
    # 手动层 = 当前 wl.txt 里、不在模块默认白名单中的条目（用户自己加的，或老版本留下的）
    # 默认层 = 模块默认白名单 + 规则源 @@ 例外 + 10007 例外
    # 两层只管普通规则；强制拦截名单见下面第 3 步
    wlnorm "$WL" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl.all" || { echo '白名单读取或规范化失败，未发布规则' >&2; build_unlock; return 1; }
    # 自动推导层 = 当前白名单 - 默认白名单
    # 默认层 = rules/whitelist.default + rules/vendor_allow.default（厂商系统服务放行，
    # 只写精确域名；独立文件不改用户 whitelist.txt，老用户升级也能生效）。
    _vdef="$MODDIR/rules/vendor_allow.default"
    if [ -f "$MODDIR/rules/whitelist.default" ]; then
      wlnorm "$MODDIR/rules/whitelist.default" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl.def" || { echo '默认白名单处理失败，未发布规则' >&2; build_unlock; return 1; }
    else
      : > "$t.wl.def" || { build_unlock; return 1; }
    fi
    if [ -f "$_vdef" ] && [ ! -L "$_vdef" ] && [ -r "$_vdef" ]; then
      wlnorm "$_vdef" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl.vdef" || { echo '厂商放行清单读取失败，未发布规则' >&2; build_unlock; return 1; }
      cat "$t.wl.def" "$t.wl.vdef" | sort -u > "$t.wl.def.m" && mv -f "$t.wl.def.m" "$t.wl.def" || { build_unlock; return 1; }
      rm -f "$t.wl.vdef"
    fi
    if [ -s "$t.wl.def" ]; then
      $AWK 'NR==FNR{d[$1]=1;next} !($1 in d)' "$t.wl.def" "$t.wl.all" > "$t.wl.auto" || { echo '默认白名单处理失败，未发布规则' >&2; build_unlock; return 1; }
    else
      cp "$t.wl.all" "$t.wl.auto" || { build_unlock; return 1; }
    fi
    # v3.9.24 起不再并上 whitelist.user.txt：它是旧版界面「保存白名单」时把文本框全文
    # （含全部默认域名）原样存下来的一份，并不代表用户手动加过什么
    sort -u "$t.wl.auto" > "$t.wl.manual" || { build_unlock; return 1; }; rm -f "$t.wl.auto"
    # 用户明确从文本框删除的默认条目不再自动放行；后续新增默认域名仍可兼容老用户。
    if [ -s "$DATA/whitelist.default.disabled" ]; then
      wlnorm "$DATA/whitelist.default.disabled" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl.disabled" || { echo '默认白名单状态读取失败，未发布规则' >&2; build_unlock; return 1; }
      if [ -s "$t.wl.disabled" ]; then
        $AWK 'NR==FNR{d[$1]=1;next} !($1 in d)' "$t.wl.disabled" "$t.wl.def" > "$t.wl.def2" && mv "$t.wl.def2" "$t.wl.def" || { build_unlock; return 1; }
      fi
      rm -f "$t.wl.disabled"
    fi
    # 默认层：默认白名单 + 规则源里的 @@ 例外。
    # 注意：10007 的 except 表**不在这里** —— 它只对 ling10007 源自己生效（见上面拼源处），
    # 否则会变成全局豁免，把其他源的广告域名一起放行。
    cat "$t.wl.def" > "$t.wl.raw" || { build_unlock; return 1; }
    if [ -f "$_mid" ]; then sort -u "$_mid" >> "$t.wl.raw" || { build_unlock; return 1; }; fi
    sort -u "$t.wl.raw" > "$t.wl.default" || { build_unlock; return 1; }
    # 全量白名单（手动 + 默认），用于「列出哪些域名被放行」
    cat "$t.wl.manual" "$t.wl.default" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl" || { build_unlock; return 1; }
    rm -f "$_mid"

    # 1) 先用【默认层】过滤：默认白名单里的域名不拦
    if [ -s $t.wl.default ]; then
      $AWK 'NR==FNR{
              w=$1
              if (w ~ /^\*\./) { wild[substr(w,3)]=1 }
              else { base[w]=1; wild[w]=1 }
              next }
            { d=$1; if (d in base) next; if (d in wild) next
              t=d; while (sub(/^[^.]+\./,"",t)) { if (t in wild && index(t,".")>0) next }
              print }' "$t.wl.default" "$t.dom" > "$t.fin" || { build_unlock; return 1; }
    else
      cp "$t.dom" "$t.fin" || { build_unlock; return 1; }
    fi

    # 2) 再用【手动层】过滤一次：白名单里默认名单之外的条目，同样不拦普通规则
    if [ -s $t.wl.manual ]; then
      $AWK 'NR==FNR{
              w=$1
              if (w ~ /^\*\./) { wild[substr(w,3)]=1 }
              else { base[w]=1; wild[w]=1 }
              next }
            { d=$1; if (d in base) next; if (d in wild) next
              t=d; while (sub(/^[^.]+\./,"",t)) { if (t in wild && index(t,".")>0) next }
              print }' "$t.wl.manual" "$t.fin" > "$t.fin3" && mv "$t.fin3" "$t.fin" || { build_unlock; return 1; }
    fi

    # 3) 强制拦截最后加：优先级高于默认白名单、10007 例外、以及白名单文本框里原有的条目。
    #    只让位给「用户在界面里明确加过」的条目（whitelist.manual.txt，保存白名单时由 wl_save 记下）。
    #    以前「手动层」能压过强制拦截，而手动层 = 白名单里不在当前默认名单中的条目 ——
    #    老版本铺进去的默认域名、点「保存白名单」时整份默认名单，都会被算成手动层，
    #    XSOF 那几个域名在真机上就是这样一直没拦住。
    #    要放行某个强制域名：在白名单里加上它再保存
    _fb=$DATA/force_block.txt
    if [ -s "$_fb" ]; then
      norm < "$_fb" | sort -u > $t.fb2
      if [ -s $t.fb2 ]; then
        # 先把结果里的强制域名全部剔掉，再加回没被用户明确放行的那些
        $AWK 'NR==FNR{f[$1]=1;next} !($1 in f)' $t.fb2 $t.fin > $t.fin3 && mv $t.fin3 $t.fin
        : > "$t.wl.user" || { build_unlock; return 1; }
        if [ -e "$DATA/whitelist.manual.txt" ] || [ -L "$DATA/whitelist.manual.txt" ]; then
          wlnorm "$DATA/whitelist.manual.txt" > "$t.wl.raw" && sort -u "$t.wl.raw" > "$t.wl.user" || { echo '手动白名单读取失败，未发布规则' >&2; build_unlock; return 1; }
        fi
        if [ -s "$t.wl.user" ]; then
          # 和白名单过滤同一套判据：域名本身、它的上级域名、*.上级域名 任一在名单里就算放行
          $AWK 'NR==FNR{ m[$1]=1; if ($1 ~ /^\*\./) m[substr($1,3)]=1; next }
                { d=$1; if (d in m) next
                  t=d; while (sub(/^[^.]+\./,"",t)) { if (t in m && index(t,".")>0) next }
                  print }' "$t.wl.user" "$t.fb2" > "$t.fb3" && mv "$t.fb3" "$t.fb2" || { build_unlock; return 1; }
        fi
        rm -f $t.wl.user
        cat $t.fin $t.fb2 | sort -u > $t.fin3 && mv $t.fin3 $t.fin
      fi
      rm -f $t.fb2
    fi
    rm -f $t.wl.all $t.wl.def $t.wl.manual $t.wl.default
    $AWK '{print "0.0.0.0 " $1}' $t.fin >> $t.hosts
  fi
  # 最后一道保险：应用安装校验/系统关键域名永远不许进 hosts。
  # 不管哪个源、哪个白名单逻辑出错，这里统一剔除，从根上杜绝「装不上 APK」。
  # 以前是「每个域名跑一次 awk」，9 个域名 = 把 17 万行整个重写 9 遍（实测约 400ms，
  # 手机上更久）。改成一次遍历、一次重写：把 9 个域名先装进数组，一趟过滤掉。
  $AWK '
    BEGIN {
      n = split("api.installer.xiaomi.com app-installer-cn.heytapmobi.com preview-api.installer.xiaomi.com installer-drcn.hispace.dbankcloud.cn installer-drcn.hispace.dbankcloud.com installer-drcn.hispace.dbankcloud.eu installer-drcn.hispace.hihonorcloud.cn installer-drcn.hispace.hihonorcloud.com installer-drcn.hispace.hihonorcloud.eu", a, " ")
      for (i = 1; i <= n; i++) crit[a[i]] = 1
    }
    !($2 in crit)' $t.hosts > $t.hosts.clean2 2>/dev/null && mv $t.hosts.clean2 $t.hosts
  write_clean_hosts || { echo '无法生成干净 hosts' >&2; build_unlock; return 1; }
  # ⚠ disabled 状态：上面整段规则生成被跳过，$t.hosts 只有 3 行模板。
  # 这时绝不能把它当成「新规则」覆盖 hosts.full —— 会把十几万条规则冲成 3 行，
  # 用户再打开拦截就变成 0 条（v3.9.84 实机复现：关一次拦截，规则全没）。
  if [ -f "$DATA/disabled" ]; then
    # 只把 clean 模板写进生效文件（关闭状态本来就该是干净的），
    # hosts.full 保持上次的完整规则不动，build.rev 也不动（逻辑没变）
    build_work_cleanup || { echo '规则临时目录含未知残留，已保留' >&2; build_unlock; return 1; }
    build_unlock
    return 0
  fi
  # 全局规则骤降护栏（思路来自 nora-adblock 的 RULE_DROP_GUARD）：
  # 单源护栏 valid_list 只能挡住「某个源返回垃圾」，挡不住「多个源同时异常」
  # 或「用户误操作把所有源关掉」——那种情况总条数会暴跌，用户会以为模块坏了，
  # 而且旧规则已经被覆盖就找不回来。
  # 这里比对「新规则 vs 现有 hosts.full」：新比旧少 30% 以上且差额超 1000 条就拒绝覆盖。
  _new_n=$(grep -c '^0\.0\.0\.0' $t.hosts 2>/dev/null); _new_n=${_new_n:-0}
  _old_n=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _old_n=${_old_n:-0}
  if [ "$BUILD_REPLACE_LEGACY" = 1 ] && [ "$_new_n" -eq 0 ]; then
    echo '拒绝用空规则替换旧完整副本' >&2; build_work_cleanup; build_unlock; return 1
  fi
  if [ "$_old_n" -gt 1000 ] && [ "$_new_n" -lt "$_old_n" ]; then
    _diff=$((_old_n - _new_n))
    if [ "$_diff" -gt 1000 ] && [ $((_new_n * 10)) -lt $((_old_n * 7)) ]; then
      # 用户明确关掉了很多源时会触发，所以只在「源数量没变」时判定为异常
      _src_before=${_SRCN_BEFORE:-0}
      _src_now=$(grep -c '|1|' "$CONF" 2>/dev/null); _src_now=${_src_now:-0}
      if [ "$_src_before" -eq "$_src_now" ] && [ "$_src_now" -gt 0 ]; then
        echo "⚠ 新规则 $_new_n 条，比现有 $_old_n 条少 $_diff 条（超 30% 且 >1000）" >&2
        echo "  已拒绝覆盖，保留现有规则。确实要应用请在「规则来源」里确认源都正常后再点「重新生成」。" >&2
        echo "guard_blocked=1" >&2
        build_unlock
        return 1
      fi
    fi
  fi
  # 在 build 锁内暂存新副本；写入生效 hosts 失败时旧副本始终不动。
  # 不能在释放锁后恢复旧快照，否则会覆盖其他重建刚生成的规则。
  _build_stage=$(umask 077; mktemp -d "$DATA/.build-publish.XXXXXXXX") || { build_unlock; return 1; }
  if [ -L "$_build_stage" ] || [ ! -d "$_build_stage" ] || [ "$(stat -c '%u:%a' "$_build_stage" 2>/dev/null)" != 0:700 ]; then
    echo '规则临时目录不可信，已保留现场' >&2; build_unlock; return 1
  fi
  _full_stage=$_build_stage/full
  if ! cp "$t.hosts" "$_full_stage" || ! chmod 644 "$_full_stage" || ! (umask 077; set -C; printf '%s\n' "$BUILDREV" > "$_build_stage/rev") || ! build_targets_check || [ "$(build_target_state "$DATA/.srcs.prev")" != "$BUILD_SRC_STATE" ]; then
    rm -f "$_full_stage" "$_build_stage/rev"; rmdir "$_build_stage" 2>/dev/null; build_unlock; return 1
  fi
  if [ "${ADB_UPGRADE_RULES:-0}" = 1 ]; then
    for _upgrade_flag in disabled paused suspended; do
      if [ -e "$DATA/$_upgrade_flag" ] || [ -L "$DATA/$_upgrade_flag" ]; then
        echo '升级期间开关状态变化，未覆盖完整规则' >&2
        rm -f "$_full_stage" "$_build_stage/rev"; rmdir "$_build_stage" 2>/dev/null; build_work_cleanup; build_unlock; return 1
      fi
    done
  fi
  # Only publish the disk candidate; the manager-facing inode is a separate
  # commit. Never rename it from a generator, even with ADB_NO_MOUNT=1.
  if ! build_targets_check || [ "$(build_target_state "$DATA/.srcs.prev")" != "$BUILD_SRC_STATE" ] || ! mv -fT "$_full_stage" "$DATA/hosts.full"; then
    echo '规则目标已改变或无法安全发布' >&2
    rm -f "$_full_stage" "$_build_stage/rev"; rmdir "$_build_stage" 2>/dev/null; build_unlock; return 1
  fi
  # Full and revision are separate atomic renames, not one atomic transaction.
  # Never claim success if the revision target changed or publication failed.
  if [ "$(build_target_state "$DATA/build.rev")" != "$BUILD_REV_STATE" ] || ! mv -fT "$_build_stage/rev" "$DATA/build.rev"; then
    echo '规则已发布但版本记录未发布，请人工核查' >&2
    rm -f "$_build_stage/rev"; rmdir "$_build_stage" 2>/dev/null; build_unlock; return 1
  fi
  if [ -f "$t.srcs.prev" ]; then
    if [ "$(build_target_state "$DATA/.srcs.prev")" != "$BUILD_SRC_STATE" ] || ! mv -fT "$t.srcs.prev" "$DATA/.srcs.prev"; then
      echo '规则已发布但来源历史未更新，请人工核查' >&2; rmdir "$_build_stage" 2>/dev/null; build_unlock; return 1
    fi
  fi
  rmdir "$_build_stage" 2>/dev/null || { build_unlock; return 1; }
  build_work_cleanup || { echo '规则临时目录含未知残留，已保留' >&2; build_unlock; return 1; }
  build_unlock
}

cnt() { n=$(grep -c "$1" "$2" 2>/dev/null); echo ${n:-0}; }
count_rules() { cnt '^0\.0\.0\.0 ' "$HOSTS"; }
hosts_match_status() {
  if [ ! -r /system/etc/hosts ] || [ -L /system/etc/hosts ] || [ -L "$DATA/hosts.full" ] || [ ! -f "$DATA/hosts.full" ] || [ ! -r "$DATA/hosts.full" ]; then
    echo hosts_match=unknown; return
  fi
  cmp -s /system/etc/hosts "$DATA/hosts.full" 2>/dev/null
  case "$?" in
    0) echo hosts_match=1 ;;
    1) echo hosts_match=0 ;;
    *) echo hosts_match=unknown ;;
  esac
}
hosts_prepared_status() {
  for _hp in "$HOSTS" "$DATA/hosts.full"; do
    if [ ! -f "$_hp" ] || [ -L "$_hp" ] || [ ! -r "$_hp" ]; then echo hosts_prepared=unknown; return; fi
  done
  cmp -s "$HOSTS" "$DATA/hosts.full"
  case "$?" in 0) echo hosts_prepared=1 ;; 1) echo hosts_prepared=0 ;; *) echo hosts_prepared=unknown ;; esac
}
# Diagnostic only. Never pass this result to a mount/unmount decision.
# A deleted source path by itself is not enough: corroborate the live inode.
hosts_mount_hint() {
  _hint=$($AWK '
    NF < 10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+:[0-9]+$/ { bad=1; next }
    { sep=0; for(i=7;i<=NF;i++) if($i=="-"){sep=i;break}
      if(!sep || sep+3>NF) {bad=1; next}
      if($5=="/") root=1
      # 已知管理器（KSU 元模块等）的父 overlay 不算占用，否则 KSU 下首页会
      # 一直显示“被另一份规则占用”，实际只是父挂载。
      if($5=="/system/etc" || ($5=="/system" && $(sep+1)=="overlay")) {
        if(!($(sep+1)=="overlay" && ($(sep+2)=="KSU" || $(sep+2)=="overlay" || $(sep+2)=="APatch" || $(sep+2)=="magisk"))) parent=1
      }
      if($5=="/system/etc/hosts") {count++; source=$4}
    }
    END {
      if(bad || !root) exit 1
      if(!parent && count==1 && (source=="/adb/modules/ksu_adblock/system/etc/hosts//deleted" ||
                                 source=="/data/adb/modules/ksu_adblock/system/etc/hosts//deleted")) print "maybe-old"
      else if(parent || count) print "occupied"
      else print "none"
    }' /proc/self/mountinfo 2>/dev/null) || { echo hosts_mount_hint=unknown; return; }
  if [ "$_hint" = maybe-old ]; then
    _hint=occupied
    if [ -f "$HOSTS" ] && [ ! -L "$HOSTS" ] && [ -f /system/etc/hosts ] && [ ! -L /system/etc/hosts ]; then
      _new_id=$(stat -c '%d:%i' "$HOSTS" 2>/dev/null) || _new_id=
      _old_id=$(stat -c '%d:%i:%h' /system/etc/hosts 2>/dev/null) || _old_id=
      if [ -n "$_new_id" ] && [ "${_old_id##*:}" = 0 ] && [ "${_old_id%:*}" != "$_new_id" ]; then _hint=old-module-file; fi
    fi
  fi
  echo "hosts_mount_hint=$_hint"
}
# 首页和状态页不能把读取错误当作零条规则。
status_count() {
  _count=$(grep -c '^0\.0\.0\.0 ' "$1" 2>/dev/null); _rc=$?
  case "$_rc" in 0|1) echo "$_count" ;; *) echo unknown ;; esac
}
status_rules() {
  if [ ! -e "$DATA/hosts.full" ] && [ ! -L "$DATA/hosts.full" ]; then
    status_count "$HOSTS"; return
  fi
  [ -f "$DATA/hosts.full" ] && [ ! -L "$DATA/hosts.full" ] || { echo unknown; return; }
  status_count "$DATA/hosts.full"
}
# 读路径：pid 文件有效就用它；缺失/失效时只读扫描唯一真实监听器，不写文件。
fgwatch_live() {
  _fp=
  [ -f "$DATA/fgwatch.pid" ] && read -r _fp < "$DATA/fgwatch.pid" 2>/dev/null
  fgwatch_pid_ok "$_fp" && return 0
  [ -n "$(pid_exact_find "$MODDIR/scripts/fgwatch.sh")" ]
}
rollback_unsuspend() {
  touch "$DATA/paused" 2>/dev/null
  [ "${_SKIP_LEGACY:-0}" != 1 ] || sh "$MODDIR/scripts/skipapk.sh" setoff >/dev/null 2>&1
  # 不能在未确认归属时卸载其他模块的 hosts；保留标记并明确报告状态不确定。
  echo '已尝试保留暂停标记；挂载状态不确定，请检查后重试' >&2
}

# —— 精确进程查找 / PID 记录恢复 ——
# 软重启或升级可能清掉 pid 文件，而旧 worker 仍活着并占着 daemon 锁：
# 新 worker 抢不到锁就退出、也不会重写 pid，状态页和自动恢复于是永远找不到它。
# 只按命令行里精确的脚本路径（排除自身与僵尸）找唯一候选；
# 多个候选、读取失败或无法确认时保持未知：不猜测，也不向任何进程发信号。
pid_exact_find() { # <脚本绝对路径> [必需参数]，成功时输出唯一 pid
  _pe_path=$1; _pe_need=${2:-}
  [ -n "$_pe_path" ] || return 1
  _pe_base=${_pe_path##*/}
  # 命令行里出现脚本名只作预筛，下面还要逐参数精确比对完整路径。
  _pe_cands=$(grep -l -e "$_pe_base" /proc/[0-9]*/cmdline 2>/dev/null) || :
  _pe_n=0; _pe_one=
  for _pe_f in $_pe_cands; do
    _pe_p=${_pe_f#/proc/}; _pe_p=${_pe_p%/cmdline}
    case "$_pe_p" in ''|*[!0-9]*) continue ;; esac
    [ "$_pe_p" != "$$" ] || continue
    _pe_st=; { IFS= read -r _pe_st < "/proc/$_pe_p/stat"; } 2>/dev/null || continue
    _pe_st=${_pe_st##*) }; set -f; set -- $_pe_st; set +f
    case "${1:-}" in Z|X|'') continue ;; esac
    _pe_ppid=${2:-}
    case "$_pe_ppid" in ''|*[!0-9]*) _pe_ppid=0 ;; esac
    _pe_args=$(tr '\000' '\n' < "$_pe_f" 2>/dev/null) || continue
    printf '%s\n' "$_pe_args" | grep -qxF -e "$_pe_path" || continue
    if [ -n "$_pe_need" ]; then
      printf '%s\n' "$_pe_args" | grep -qxF -e "$_pe_need" || continue
    fi
    # 只取最上层那个（父进程不是自己的同脚本进程）。监听器的 logcat 管道子 shell
    # 命令行与主进程一模一样，不能把它也当成另一个守护。
    _pe_child=0
    for _pe_g in $_pe_cands; do
      _pe_q=${_pe_g#/proc/}; _pe_q=${_pe_q%/cmdline}
      [ "$_pe_q" = "$_pe_ppid" ] && { _pe_child=1; break; }
    done
    [ "$_pe_child" = 0 ] || continue
    _pe_n=$((_pe_n + 1)); _pe_one=$_pe_p
  done
  [ "$_pe_n" = 1 ] || return 1
  printf '%s\n' "$_pe_one"
}
pid_record_write() { # <DATA 下的 pid 文件> <pid>
  _prw_f=$1; _prw_p=$2
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || return 1
  case "$_prw_f" in "$DATA"/*) [ "${_prw_f%/*}" = "$DATA" ] || return 1 ;; *) return 1 ;; esac
  [ ! -L "$_prw_f" ] || return 1
  if [ -e "$_prw_f" ] && [ ! -f "$_prw_f" ]; then return 1; fi
  _prw_tmp=$DATA/.pid.$$.${_prw_f##*/}
  if [ -L "$_prw_tmp" ] || { [ -e "$_prw_tmp" ] && [ ! -f "$_prw_tmp" ]; }; then return 1; fi
  (umask 077; printf '%s\n' "$_prw_p" > "$_prw_tmp") || return 1
  mv -f -- "$_prw_tmp" "$_prw_f" || { rm -f -- "$_prw_tmp"; return 1; }
}
fgwatch_pid_ok() { # <pid>：仅当该 pid 仍是 fgwatch.sh 时成功
  _fp=$1
  [ -n "$_fp" ] && kill -0 "$_fp" 2>/dev/null &&
    grep -qa /fgwatch.sh "/proc/$_fp/cmdline" 2>/dev/null
}
fgwatch_record_recover() { # pid 文件缺失/失效时恢复唯一的真实监听器记录，输出 pid
  _frr=$(pid_exact_find "$MODDIR/scripts/fgwatch.sh") || return 1
  pid_record_write "$DATA/fgwatch.pid" "$_frr" || return 1
  printf '%s\n' "$_frr"
}

# 旧安装保留联动；只有明确、有效的独立模式标记才停止联动。
case "$1" in
  enable|disable|suspend|unsuspend|rollback)
    _SKIP_LEGACY=1
    if [ -L "$DATA/skip_independent" ] || [ -e "$DATA/skip_independent" ]; then
      if [ ! -L "$DATA/skip_independent" ] && [ -f "$DATA/skip_independent" ] && [ ! -s "$DATA/skip_independent" ]; then
        _SKIP_LEGACY=0
      else
        echo '跳过组件模式状态未知：独立模式标记无效，未修改状态' >&2
        exit 1
      fi
    fi ;;
esac

case "$1" in
  rollback)
    # 恢复上次更新前的规则（保存于 update 时；失败更新/误更新后使用）
    if [ ! -s "$DATA/hosts.prev" ]; then
      echo "没有可恢复的备份（还没成功更新过，或备份被清理）"
      exit 0
    fi
    [ -f "$DATA/disabled" ] && { echo "拦截处于禁用状态，先启用再回滚"; exit 0; }
    build_lock || { echo "恢复失败：规则正在生成"; exit 1; }
    hosts_source_valid "$DATA/hosts.prev" && build_target_state "$DATA/hosts.full" >/dev/null || exit 1
    _rollback=$(umask 077; mktemp "$DATA/.rollback.XXXXXXXX") || exit 1
    if ! cp "$DATA/hosts.prev" "$_rollback" || ! chmod 644 "$_rollback" || ! mv -fT "$_rollback" "$DATA/hosts.full"; then
      rm -f "$_rollback"; echo '恢复失败'; exit 1
    fi
    if [ ! -f "$DATA/paused" ] && [ ! -f "$DATA/suspended" ]; then
      mount_now || { echo '规则候选已回滚；系统当前视图未确认'; echo 'hosts-candidate-pending=1'; exit 1; }
    fi
    echo "已恢复到 $(cat $DATA/hosts.prev.time 2>/dev/null || echo '上次更新前') 的规则（$(cnt '^0\.0\.0\.0 ' "$DATA/hosts.full") 条）"
    if [ -f "$DATA/paused" ] || [ -f "$DATA/suspended" ]; then echo 'apply-deferred'; fi
    echo "注意：重新生成或更新规则会重新使用当前规则源，可能覆盖本次回滚。" ;;
  stop-tasks)
    # 卸载专用：结束本模块的一次性后台任务与子进程；不新建锁、不改规则。
    # service.sh 用 “sleep N; sh <模块脚本> ...” 在后台排队，卸载后这些定时
    # 任务仍可能重锁路径或重装组件，所以按命令行精确匹配后结束。
    _st_me=$$
    # 从副本运行或从模块目录运行：两种路径都要覆盖。
    _st_roots="$MODDIR ${ADB_MODDIR:-/data/adb/modules/ksu_adblock}"
    for _st_f in $(grep -l -e "/scripts/" /proc/[0-9]*/cmdline 2>/dev/null); do
      _st_p=${_st_f#/proc/}; _st_p=${_st_p%/cmdline}
      case "$_st_p" in ''|*[!0-9]*) continue ;; esac
      [ "$_st_p" != "$_st_me" ] || continue
      _st_line=
      { IFS= read -r _st_line < "/proc/$_st_p/stat"; } 2>/dev/null || continue
      _st_line=${_st_line##*) }; set -f; set -- $_st_line; set +f
      case "${1:-}" in Z|X|'') continue ;; esac
      _st_args=$(tr '\000' '\n' < "/proc/$_st_p/cmdline" 2>/dev/null) || continue
      _st_hit=0
      for _st_root in $_st_roots; do
        case "$_st_args" in
          *"$_st_root/scripts/"*) _st_hit=1; break ;;
          *"$_st_root/scripts"*) _st_hit=1; break ;;
        esac
      done
      [ "$_st_hit" = 1 ] && kill -TERM "$_st_p" 2>/dev/null || :
    done
    echo stopped-tasks ;;
  uninstall-unmount)
    # 卸载专用：只卸载能确认属于本模块的 hosts 挂载；未知挂载保持原样。
    if mount_clear_or_own 2>/dev/null; then
      flush_dns
      echo hosts-clean
    else
      echo hosts-unknown
      exit 1
    fi ;;
  pause)
    mount_clear_or_own || { echo '暂停未确认：挂载归属未知' >&2; exit 1; }
    # 暂停拦截（应用排除用）：就地写干净 hosts，**不动挂载**。
    # 必须保持轻量：fgwatch 在每次应用切换时都会调一次，如果这里 umount/重挂，
    # 切一次应用就是一轮挂载风暴（慢、还可能和系统解析器抢文件）。
    # 要让「检测挂载」的 App 也看不到改动，用 suspend（下面那个），它才真卸载。
    [ -f "$DATA/paused" ] && { echo ok; exit 0; }
    touch $DATA/paused
    [ -s "$DATA/hosts.clean" ] || write_clean_hosts || { rm -f "$DATA/paused"; echo 'pause-clean-failed'; exit 1; }
    if ! write_hosts "$DATA/hosts.clean"; then
      rm -f "$DATA/paused"; echo "pause-failed"; exit 1
    fi
    mount_clear_or_own || { echo 'pause-mount-unconfirmed'; exit 1; }
    flush_dns
    sh "$SELF" status-desc >/dev/null 2>&1
    echo ok ;;
  resume)
    mount_clear_or_own || { echo '恢复未确认：挂载归属未知' >&2; exit 1; }
    if low_detect_on && [ ! -f "$DATA/suspended" ]; then
      # 低检测模式期间不挂 hosts；resume 只清理暂停标记，不重新挂载。
      rm -f "$DATA/paused" "$DATA/hosts.paused"
      sh "$SELF" status-desc >/dev/null 2>&1
      echo ok; return 0
    fi
    # 恢复拦截。两种暂停来源，代价必须区分开：
    #   · 应用排除（fgwatch 每次切 App 都调）：挂载一直都在，只需把 hosts 内容写回完整规则，
    #     mount_now 发现内容和目标一致就直接返回，几乎零成本；
    #   · 临时暂停 suspend：挂载被真卸掉了，必须重挂。
    # 以前这里无条件 _MOUNT_FORCE 重挂，等于每次切出被排除的 App 都卸载重挂一遍（挂载风暴）
    if [ -f "$DATA/suspended" ] && [ "${ADB_UNSUSPENDING:-0}" != 1 ]; then
      echo 'resume-deferred: 临时暂停仍在进行' >&2; exit 1
    fi
    if [ ! -f "$DATA/paused" ] && [ -s "$DATA/hosts.full" ] && cmp -s /system/etc/hosts "$DATA/hosts.full"; then
      echo ok; exit 0
    fi
    _mounted=0
    grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null && _mounted=1
    if [ ! -f "$DATA/disabled" ]; then
      if [ -L "$DATA/hosts.full" ] || { [ -e "$DATA/hosts.full" ] && { [ ! -f "$DATA/hosts.full" ] || [ ! -r "$DATA/hosts.full" ]; }; }; then
        echo 'resume-rules-unknown: 完整规则副本不可确认' >&2; exit 1
      fi
      if [ ! -s "$DATA/hosts.full" ]; then
        if [ "${ADB_AUTOMATIC_RESUME:-0}" = 1 ]; then
          sh "$MODDIR/scripts/rebuild_gate.sh" claim >/dev/null 2>&1 || { echo 'resume-build-unconfirmed' >&2; exit 1; }
        fi
        build || { echo "resume-build-failed"; exit 1; }
      fi
      if [ "$_mounted" = 1 ]; then
        flush_dns
        mount_now resume-full || { echo "resume-mount-failed"; exit 1; }
      else
        _MOUNT_FORCE=1 mount_now resume-full || { echo "resume-mount-failed"; exit 1; }
      fi
    fi
    rm -f "$DATA/paused"
    rm -f "$DATA/hosts.paused"
    sh "$SELF" status-desc >/dev/null 2>&1
    echo ok ;;
  status)
    [ -f $DATA/disabled ] && echo enabled=0 || echo enabled=1
    # rules = 规则总数（hosts.full），不是「当前生效条数」。
    # 关闭拦截时生效文件是干净的 3 行，但规则副本里还是 17 万条 ——
    # 以前这里读生效文件，界面就显示「已拦截域名数 0」，看着像规则全丢了。
    echo rules=$(status_rules)
    echo live=$(status_count /system/etc/hosts)
    _first=; if IFS= read -r _first < /system/etc/hosts 2>/dev/null || [ -n "$_first" ]; then
      case "$_first" in '# ksu_adblock'*) echo active=1 ;; *) echo active=0 ;; esac
    elif [ -r /system/etc/hosts ] && [ ! -s /system/etc/hosts ]; then echo active=0
    else echo active=unknown; fi
    if grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null; then echo mounted=1; else echo mounted=0; fi
    hosts_match_status
    echo cap=$(cat $DATA/cap 2>/dev/null || echo 200000)
    echo updated=$(cat $DATA/last_update 2>/dev/null || echo never)
    [ -f $DATA/auto_update ] && echo auto=1 || echo auto=0
    # watcher 现在表示 fgwatch（logcat 事件驱动）是否在跑
    # pid 还得确实是 fgwatch.sh：重启后旧 pid 可能正被别的进程占着，只看「活着」会误报「守护运行中」。
    # pid 文件缺失时读路径扫描唯一真实进程，不写文件。
    if fgwatch_live; then echo watcher=1; else echo watcher=0; fi
    [ -f $DATA/paused ] && echo paused=1 || echo paused=0
    low_detect_on && echo lowdetect=1 || echo lowdetect=0
    if command -v nsenter >/dev/null 2>&1 || { [ -n "$BB" ] && $BB nsenter --help >/dev/null 2>&1; }; then echo nsenter=1; else echo nsenter=0; fi
    ;;
  suspend)  # suspend [分钟]：临时卸载拦截，到期自动恢复（给检测挂载的 App 用）
    # 已关闭拦截时再记「暂停」会让到期恢复和关闭状态互相打架，直接拒绝。
    if [ -f "$DATA/disabled" ]; then echo '暂停失败：拦截已关闭，无需暂停' >&2; exit 1; fi
    if low_detect_on; then echo '暂停失败：低检测模式已停用 hosts 挂载，无需暂停' >&2; exit 1; fi
    mount_clear_or_own || { echo '暂停失败：无法安全卸载未知挂载，状态未修改' >&2; exit 1; }
    # 支持小数（0.1 分钟 = 6 秒），界面允许用户填 0.1 这种值。
    # 以前 case 只认纯数字，0.1 会被判成非法 → 静默改成 15 分钟。
    _min=${2:-15}
    case "$_min" in ''|*[!0-9.]*) _min=15 ;; esac
    # 用 awk 做小数比较与秒数换算（不用 bc，手机不一定有）
    _secs=$($AWK -v m="$_min" 'BEGIN{v=m+0; if(v<0.0167)v=0.0167; if(v>10080)v=10080; printf "%d", v*60}')
    case "$_secs" in ''|*[!0-9]*) _secs=900 ;; esac
    _min=$($AWK -v s="$_secs" 'BEGIN{printf "%.6g", s/60}')
    touch "$DATA/suspended" || { echo '暂停失败：无法保存状态' >&2; exit 1; }
    echo $(( $(date +%s) + _secs )) > "$DATA/suspend.until" 2>/dev/null || { echo '暂停失败：无法保存恢复时间' >&2; exit 1; }
    touch "$DATA/paused" || { echo '暂停失败：无法保存暂停状态' >&2; exit 1; }
    write_clean_hosts && write_hosts "$DATA/hosts.clean" || { echo '暂停状态已保存，但未能准备干净的开机文件' >&2; exit 1; }
    flush_dns
    if [ "$_SKIP_LEGACY" = 1 ]; then
      _skip_ext=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
      if ! sh "$MODDIR/scripts/skipapk.sh" setoff >/dev/null 2>&1 || [ ! -f "$_skip_ext/skip_off" ] || [ -L "$_skip_ext/skip_off" ]; then
        echo '暂停未完成：无法确认跳过组件的暂停标记；暂停状态可能已改变' >&2; exit 1
      fi
    fi
    mount_clear_or_own || { echo '暂停未完成：挂载状态已改变' >&2; exit 1; }
    # 暂停是否成功，以 hosts 当前可见内容是否已是干净模板为准；
    # 只打印 suspended= 会让人误以为一定已停止拦截。
    if mount_view_matches "$DATA/hosts.clean" 2>/dev/null; then
      echo "suspended=$_min"
      echo 'warn=0'
    else
      echo "suspended=$_min"
      echo 'warn=1'
      echo '暂停标记已记录，但当前 hosts 尚未确认切成干净内容；拦截可能仍在生效' >&2
    fi
    # 立即刷新 KSU 模块页描述（以前不刷，用户看到「已生效」以为没暂停成功）
    sh "$SELF" status-desc >/dev/null 2>&1 ;;
  unsuspend)  # 立即恢复
    # 关闭拦截后不允许自动恢复把 hosts 重新挂上（用户反馈「关了又自己开」）。
    if [ -L "$DATA/disabled" ] || { [ -e "$DATA/disabled" ] && [ ! -f "$DATA/disabled" ]; }; then
      echo '恢复未完成：关闭状态标记异常，未恢复拦截' >&2; exit 1
    fi
    if [ -f "$DATA/disabled" ]; then
      echo '恢复未完成：拦截已关闭，未恢复' >&2; exit 1
    fi
    mount_clear_or_own || { echo '恢复未确认：挂载归属未知' >&2; exit 1; }
    if [ "${ADB_AUTOMATIC_RESUME:-0}" = 1 ]; then
      [ -f "$DATA/suspended" ] && [ ! -L "$DATA/suspended" ] &&
        [ -f "$DATA/suspend.until" ] && [ ! -L "$DATA/suspend.until" ] || exit 1
      _deadline=$(cat "$DATA/suspend.until" 2>/dev/null); _now=$(date +%s)
      case "$_deadline:$_now" in :*|*:|*[!0-9:]*) exit 1 ;; esac
      [ "${#_deadline}" -le 10 ] && [ "${#_now}" -le 10 ] && [ "$_now" -ge "$_deadline" ] || exit 1
    fi
    # 排除列表非空时，必须有仍在运行的监听器提供前台观察；不能猜测。
    # 但两种「用户/定时明确要求恢复」不能永远卡在这里：
    #   · ADB_FORCE_RESUME=1：用户手动点了「立即恢复拦截」/「启用拦截」，按用户意图强制恢复；
    #   · ADB_AUTOMATIC_RESUME=1：临时暂停已到期，若监听器不在或还没观察到前台，
    #     说明应用排除此刻无法生效；到期就该恢复拦截，由监听器下次事件再按排除暂停。
    # 只有普通 unsuspend 且前台未知时才保留「不猜测」的拒绝（测试与安全策略保持）。
    _excluded=0
    if [ -s "$DATA/excluded_apps.txt" ] && [ ! -f "$DATA/disabled" ] &&
       [ "${ADB_FORCE_RESUME:-0}" != 1 ]; then
      _fp=; _pkg=
      [ ! -f "$DATA/fgwatch.pid" ] || read -r _fp < "$DATA/fgwatch.pid"
      # pid 文件可能被软重启/升级清掉（旧监听器仍活着）：先尝试恢复真实进程记录。
      if [ -z "$_fp" ] || ! fgwatch_pid_ok "$_fp"; then
        _fp=$(fgwatch_record_recover) || _fp=
      fi
      [ ! -f "$DATA/foreground.pkg" ] || read -r _pkg < "$DATA/foreground.pkg"
      if [ -z "$_fp" ] || ! kill -0 "$_fp" 2>/dev/null || ! grep -qa /fgwatch.sh "/proc/$_fp/cmdline" 2>/dev/null || [ -z "$_pkg" ]; then
        if [ "${ADB_AUTOMATIC_RESUME:-0}" = 1 ]; then
          # 到期恢复：前台未知不能留着暂停不放。放弃本轮的排除判断，直接恢复完整拦截；
          # 监听器若后来观察到排除应用在前台会重新暂停。
          _pkg=
        else
          echo '恢复未完成：前台应用状态未知，请切换一次应用后重试' >&2; exit 1
        fi
      elif grep -qxF "$_pkg" "$DATA/excluded_apps.txt"; then
        _excluded=1
      fi
    fi
    if [ "$_excluded" = 1 ]; then
      mount_clear_or_own || { echo '恢复未确认：挂载归属未知' >&2; exit 1; }
      touch "$DATA/paused" || { echo '恢复失败：无法保留应用排除状态' >&2; exit 1; }
      write_clean_hosts && write_hosts "$DATA/hosts.clean" && mount_clear_or_own || { echo '恢复失败：无法应用排除状态' >&2; rollback_unsuspend; exit 1; }
    else
      # resume 失败时保留 suspended，供用户或守护进程重试。
      ADB_UNSUSPENDING=1 _MOUNT_FORCE=1 sh "$SELF" resume || { echo '恢复失败：规则未能生效' >&2; rollback_unsuspend; exit 1; }
    fi
    if [ "$_SKIP_LEGACY" = 1 ] && [ ! -f "$DATA/disabled" ]; then
      _skip_ext=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
      if ! sh "$MODDIR/scripts/skipapk.sh" unsetoff >/dev/null 2>&1 || [ -e "$_skip_ext/skip_off" ]; then
        echo '恢复失败：跳过组件未确认恢复' >&2
        rollback_unsuspend; exit 1
      fi
    fi
    if [ -n "$_pkg" ] && [ "$(cat "$DATA/foreground.pkg" 2>/dev/null)" != "$_pkg" ]; then
      echo '恢复失败：前台状态在恢复期间改变' >&2
      rollback_unsuspend; exit 1
    fi
    rm -f "$DATA/suspended" "$DATA/suspend.until" || { echo '恢复失败：无法清除暂停状态' >&2; exit 1; }
    sh "$SELF" status-desc >/dev/null 2>&1
    [ "$_excluded" = 1 ] && echo 'excluded=1'
    echo ok ;;
  suspend-status)
    [ -f "$DATA/disabled" ] && echo enabled=0 || echo enabled=1
    if [ -f "$DATA/suspended" ]; then
      _u=$(cat "$DATA/suspend.until" 2>/dev/null); _now=$(date +%s)
      _left=0; _valid=1; case "${_u:-x}" in ''|*[!0-9]*) _valid=0 ;; *) _left=$(( _u - _now )) ;; esac
      [ "$_left" -lt 0 ] && _left=0
      echo suspended=1; echo left=$_left; echo valid=$_valid
    else echo suspended=0; echo left=0; echo valid=1; fi ;;
  appwatch)
    # 兼容旧调用：现在统一交给 guard 管理（fgwatch 事件驱动，不再轮询）
    sh $MODDIR/scripts/guard.sh ensure >/dev/null 2>&1
    echo ok ;;
  brand)
    # 品牌检测：小米系优先用 ro.miui.ui.version.name（更准），
    # 再退到 manufacturer / brand / product 三重判断，覆盖更多 ROM
    if [ -n "$(getprop ro.miui.ui.version.name 2>/dev/null)" ]; then
      echo xiaomi
      exit 0
    fi
    case "$(getprop ro.product.brand 2>/dev/null | tr 'A-Z' 'a-z')" in
      xiaomi|redmi|poco|blackshark) echo xiaomi; exit 0 ;;
      honor) echo huawei; exit 0 ;;
      realme|oneplus) echo oppo; exit 0 ;;
      iqoo) echo vivo; exit 0 ;;
    esac
    b=$(getprop ro.product.manufacturer 2>/dev/null | tr 'A-Z' 'a-z')
    case "$b" in
      xiaomi*|redmi*|poco*|blackshark*) echo xiaomi ;;
      huawei*|honor*) echo huawei ;;
      oppo*|realme*|oneplus*) echo oppo ;;
      vivo*|iqoo*) echo vivo ;;
      samsung*) echo samsung ;;
      *) echo ;;
    esac ;;
  enable)
    _was_disabled=0
    [ ! -f "$DATA/disabled" ] || _was_disabled=1
    if [ "$_was_disabled" = 1 ]; then mount_clear_or_own || { echo '启用失败：挂载归属未知，开关未改变' >&2; exit 1; }; fi
    rm -f "$DATA/disabled" || { echo '启用失败：无法修改开关状态' >&2; exit 1; }
    if ! build; then
      if [ "$_was_disabled" = 1 ]; then
        touch "$DATA/disabled" || echo '警告：无法恢复禁用标记' >&2
      fi
      echo '启用失败：规则生成失败' >&2; exit 1
    fi
    # 临时暂停时不重新挂载；但仍要刷新模块页描述（禁用标记已删、状态已变）。
    # 明确输出 suspended=1：WebUI 里用户亲手把「启用拦截」打开时，可按其意图强制恢复，
    # 不依赖应用排除/前台观察（本次反馈：开关启用后一直停在暂停）。
    if [ -f "$DATA/suspended" ]; then
      sh "$SELF" status-desc >/dev/null 2>&1
      echo 'suspended=1'; echo 'apply-deferred'; exit 0
    fi
    if low_detect_on; then
      sh "$SELF" status-desc >/dev/null 2>&1
      echo 'lowdetect=1'; echo 'apply-deferred'; exit 0
    fi
    mount_now || { sh "$SELF" status-desc >/dev/null 2>&1; echo '启用部分成功：规则已生成，但挂载失败' >&2; exit 1; }
    if [ "$_SKIP_LEGACY" = 1 ]; then
      _skip_ext=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
      if ! sh "$MODDIR/scripts/skipapk.sh" unsetoff >/dev/null 2>&1 || [ -e "$_skip_ext/skip_off" ]; then
        sh "$SELF" status-desc >/dev/null 2>&1
        echo '启用部分成功：无法恢复跳过组件' >&2; exit 1
      fi
    fi
    if [ -f "$DATA/paused" ] || [ "${ADB_NO_MOUNT:-0}" = 1 ]; then echo 'apply-deferred'; else echo ok; fi
    # 刷新 KSU 模块页描述（enable/disable 之前没调用，界面一直显示旧状态）
    sh "$SELF" status-desc >/dev/null 2>&1 ;;
  disable)
    _disable_failed=0
    # 先判断挂载归属：真正的外挂（内容不是本模块规则）保持原样、不写标记；
    # 只有「自有挂载」或「内容与完整规则一致」的挂载才进入关闭流程。
    # 之前的顺序是先卸载、失败就 exit 1，导致自有挂载识别不出时标记没写，
    # 守护进程误判异常自动重挂（用户反馈「点了关闭，过一会又自己打开」）。
    _owned_mount=0
    if low_detect_on; then
      _owned_mount=1
    elif mount_clear 2>/dev/null; then _owned_mount=1
    elif own_hosts_mount_source >/dev/null 2>&1; then _owned_mount=1
    elif hosts_content_owned; then _owned_mount=1
    fi
    [ "$_owned_mount" = 1 ] || { echo '关闭失败：挂载归属未知，状态未修改' >&2; exit 1; }
    touch "$DATA/disabled" || { echo '关闭失败：无法写入禁用标记' >&2; _disable_failed=1; }
    if [ "$_owned_mount" = 1 ] && ! low_detect_on; then
      mount_clear_or_own || { echo '关闭：卸载未确认，已写入禁用标记，重启后不再挂载' >&2; _disable_failed=1; }
    fi
    write_clean_hosts && write_hosts "$DATA/hosts.clean" || { echo '关闭状态已保存，但未能准备干净的开机文件' >&2; _disable_failed=1; }
    flush_dns
    if low_detect_on; then
      : # 低检测模式下 hosts 未挂载，无需再动 hosts 挂载
    fi
    if [ "$_SKIP_LEGACY" = 1 ]; then
      _skip_ext=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
      if ! sh "$MODDIR/scripts/skipapk.sh" setoff >/dev/null 2>&1 || [ ! -f "$_skip_ext/skip_off" ]; then
        echo '关闭部分成功：无法停用跳过组件' >&2; _disable_failed=1
      fi
    fi
    # 无论是否部分失败都刷新描述：禁用标记已经写入，模块页不能继续显示旧状态。
    sh "$SELF" status-desc >/dev/null 2>&1
    [ "$_disable_failed" = 0 ] || exit 1
    echo ok ;;
  lowdetect)
    # 低检测模式：不挂载 hosts，避免 /system/etc/hosts 的挂载痕迹；
    # 域名拦截停用，路径锁定/开屏跳过/规则与名单仍保留。
    case "$2" in
      1)
        [ -f "$DATA/disabled" ] && { echo '低检测模式：拦截已关闭，请先开启拦截' >&2; exit 1; }
        [ -L "$DATA/lowdetect" ] && { echo '低检测模式标记异常，未修改' >&2; exit 1; }
        (umask 077; set -C; : > "$DATA/lowdetect") || { echo '低检测模式标记写入失败' >&2; exit 1; }
        mount_now lowdetect || { echo '低检测模式：现有挂载未能安全卸载；标记已保留，重启后生效' >&2; sh "$SELF" status-desc >/dev/null 2>&1; exit 1; }
        sh "$SELF" status-desc >/dev/null 2>&1
        echo 'low-detect=1'; echo ok ;;
      0)
        [ -L "$DATA/lowdetect" ] && { echo '低检测模式标记异常，未修改' >&2; exit 1; }
        rm -f "$DATA/lowdetect" || { echo '低检测模式关闭失败' >&2; exit 1; }
        # 关闭低检测后恢复完整 hosts 挂载；归属不明时保留标记，避免界面误以为已恢复。
        if _MOUNT_FORCE=1 mount_now; then
          sh "$SELF" status-desc >/dev/null 2>&1
          echo 'low-detect=0'
        else
          (umask 077; set -C; : > "$DATA/lowdetect") 2>/dev/null
          echo '低检测模式关闭：现有挂载归属未知，未恢复 hosts 拦截' >&2
          sh "$SELF" status-desc >/dev/null 2>&1
          exit 1
        fi
        echo ok ;;
      *) echo 'usage: adblock.sh lowdetect 0|1' >&2; exit 2 ;;
    esac ;;
  auto)
    _auto=$DATA/auto_update
    [ ! -L "$_auto" ] && { [ ! -e "$_auto" ] || [ -f "$_auto" ]; } || exit 1
    case "$2" in
      1) [ -f "$_auto" ] || (umask 077; set -C; : > "$_auto") || exit 1 ;;
      0) rm -f "$_auto" || exit 1 ;;
      *) exit 2 ;;
    esac ;;
  rebuild)
    # Optional evidence of reaching this case, not of liveness or rebuild success.
    if [ -n "${ADB_REBUILD_ACK_DIR:-}" ]; then
      sh "$MODDIR/scripts/rebuild_ack.sh" entered "$ADB_REBUILD_ACK_DIR" "$$" ||
        echo 'rebuild: entry acknowledgement unknown' >&2
    fi
    build || { echo 'rebuild-failed'; exit 1; }
    # 重建完成仅代表候选已落盘；是否可见必须在安全的提交入口回读。
    # 三种情况必须跳过挂载：
    #   1) ADB_NO_MOUNT=1 —— 安装期/后台重建只更新文件，重启或后面由调用方挂
    #   2) suspended —— 用户主动暂停中，重挂会破坏暂停（银行/反作弊 App 又要报挂载）
    #   3) disabled  —— 不重新启用或挂载
    if [ "${ADB_NO_MOUNT:-0}" = 1 ] || low_detect_on || [ -f "$DATA/suspended" ] || [ -f "$DATA/disabled" ]; then
      echo 'apply-deferred'
    else
      mount_now || { echo 'hosts-candidate-pending=1'; echo 'mount-failed'; exit 1; }
      [ ! -f "$DATA/paused" ] || echo 'apply-deferred'
    fi
    sh "$SELF" status-desc >/dev/null 2>&1
    echo "Rules: $(status_rules)"
    # 重建后回读生效文件，若还有关键域名残留就明确报出来（而不是让自检一直红）
    _live_n=$(grep -c '^0\.0\.0\.0' /system/etc/hosts 2>/dev/null); _live_n=${_live_n:-0}
    echo "Live: $_live_n"
    _bad=0
    for _c in api.installer.xiaomi.com app-installer-cn.heytapmobi.com; do
      grep -qwF "0.0.0.0 $_c" /system/etc/hosts 2>/dev/null && _bad=$((_bad+1))
    done
    if [ "$_bad" -gt 0 ]; then
      echo "WARN: 生效 hosts 里仍有 $_bad 个安装校验域名，请重启手机后再次自检"
    fi ;;
  sources)
    while IFS='|' read -r id en name url; do
      case "$id" in ''|'#'*) continue;; esac
      # 与 build 用同一套路径解析：builtin: 里写的相对路径优先，
      # 否则 baseline / splashdom 这类文件名不叫 <id>.txt 的源会一直显示「未下载」
      _b=""; case "$url" in builtin:*) _b=${url#builtin:} ;; esac
      if [ -n "$_b" ] && [ -f "$MODDIR/$_b" ]; then c=$(cnt . "$MODDIR/$_b")
      elif [ -f "$MODDIR/rules/$id.txt" ]; then c=$(cnt . "$MODDIR/rules/$id.txt")
      elif [ -f "$LISTS/$id.txt" ]; then c=$(cnt . "$LISTS/$id.txt")
      else c=0; fi
      # 自定义源多带一栏链接：界面按它认出哪几行是自定义的、删除时也按它删，不再自己给清单编号
      case "$id" in custom_*) echo "$id|$en|$name|$c|$url" ;; *) echo "$id|$en|$name|$c" ;; esac
    done < "$CONF"
    # 清单里不合法的行（缺名称 / 缺链接）：报给界面，带上删按钮，否则成了删不掉的幽灵条目
    if [ -s "$DATA/custom_sources.txt" ]; then
      _tmp=$DATA/.csync.$$
      cs_norm < "$DATA/custom_sources.txt" > "$_tmp" 2>/dev/null
      while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        cs_parse "$line"
        [ "$CS_OK" = 1 ] || printf '_ghost|0|%s|0|ghost\n' "$(printf '%s' "$line" | base64 | tr -d '\n')"
      done < "$_tmp"
      rm -f "$_tmp"
    fi ;;
  source_set)
    case "$3" in 0|1) ;; *) echo '无效的开关状态' >&2; exit 1 ;; esac
    case "$2" in ''|*[!a-zA-Z0-9_-]*) exit 1 ;; esac
    _sc_tmp=$(umask 077; mktemp "$DATA/.source-set.XXXXXXXX") || exit 1
    if $AWK -F'|' -v OFS='|' -v id="$2" -v v="$3" '
       $1=="#ksu-source-choice" && $2==id {next}
       $1==id {$2=v; found=1}
       {print}
       END {if(!found) exit 1; if(id !~ /^custom_/) print "#ksu-source-choice", id, v}' "$CONF" > "$_sc_tmp" &&
       mv -fT "$_sc_tmp" "$CONF"; then :
    else rm -f "$_sc_tmp"; echo '规则源设置失败' >&2; exit 1; fi ;;
  mount)
    if [ -f "$DATA/suspended" ] || [ -f "$DATA/disabled" ]; then
      echo 'fail: 当前处于暂停或禁用状态，未挂载'; exit 1
    fi
    if _MOUNT_FORCE=1 mount_now; then
      sh "$SELF" status-desc >/dev/null 2>&1
      echo ok
    else
      echo fail
      exit 1
    fi ;;
  queue-hosts-off|cancel-hosts-off)
    [ "$(boot_off_status)" != unknown ] || exit 1
    _off=$DATA/hosts.off-next-boot
    if [ "$1" = queue-hosts-off ]; then
      [ ! -f "$DATA/disabled" ] && manager_hosts_can_stage || { echo 'queue-blocked'; exit 1; }
      [ -f "$_off" ] || (umask 077; set -C; : > "$_off") || exit 1
      [ "$(boot_off_status)" = 1 ] || exit 1
      echo hosts-off-next-boot=1
    else
      rm -f "$_off" && [ "$(boot_off_status)" = 0 ] || exit 1
      echo hosts-off-next-boot=0
    fi ;;
  stage-hosts|boot-hosts)
    # Boot runs before the verified manager hands off to its mount backend.
    # Neither entry is allowed to remove, stack or modify a live mount.
    module_hosts_path_valid || { echo 'stage-blocked: 模块目录不可确认'; exit 1; }
    if [ "$1" = boot-hosts ]; then
      _bc=$(getprop sys.boot_completed 2>/dev/null) || exit 1
      [ "$_bc" = '' ] || [ "$_bc" = 0 ] || exit 1
      build_lock nowait || exit 1
    else
      build_lock || exit 1
    fi
    _boot_inactive=0
    for _flag in disabled paused suspended lowdetect; do
      [ ! -L "$DATA/$_flag" ] || { echo 'stage-blocked: invalid flag'; exit 1; }
      if [ -e "$DATA/$_flag" ]; then
        [ -f "$DATA/$_flag" ] || exit 1
        _boot_inactive=1
      fi
    done
    _off_pending=$(boot_off_status)
    [ "$_off_pending" != unknown ] || exit 1
    if [ "$1" = boot-hosts ]; then
      # KSU/Mountify 可能在 post-fs 之前就挂好了本模块的 hosts。
      # 这种“本模块自己文件”的挂载不再一律放弃准备开机文件：
      # 只更新磁盘副本，让管理器下次挂载时读到新内容；绝不在这里
      # 卸载或替换现有挂载，未知来源（其他模块/overlay）仍拒绝。
      if ! mount_clear 2>/dev/null && ! manager_hosts_can_stage; then
        echo 'hosts 或 /system/etc 挂载归属未知，未准备开机文件' >&2
        echo 'hosts-candidate-pending=1'; exit 1
      fi
      if [ "$_off_pending" = 1 ]; then
        # On a verified clean pre-mount boot, stage and verify clean bytes first.
        write_clean_hosts && write_hosts "$DATA/hosts.clean" && cmp -s "$HOSTS" "$DATA/hosts.clean" || exit 1
        [ -f "$DATA/disabled" ] || (umask 077; set -C; : > "$DATA/disabled") || exit 1
        rm -f "$DATA/hosts.off-next-boot" || exit 1
        echo 'hosts-boot-clean=1'; exit 0
      fi
    elif [ "$_off_pending" = 1 ]; then
      echo '已安排下次开机关闭，未备入新规则' >&2
      echo 'hosts-candidate-pending=1'; exit 1
    elif ! mount_clear 2>/dev/null && ! manager_hosts_can_stage; then
      echo '挂载归属未知，未准备开机文件' >&2
      echo 'hosts-candidate-pending=1'; exit 1
    fi
    if [ "$_boot_inactive" = 1 ]; then
      [ "$1" = boot-hosts ] || { echo 'stage-blocked: 暂停或禁用'; exit 1; }
      # If the manager mounts anything, it must not mount old blocking rules.
      write_clean_hosts && write_hosts "$DATA/hosts.clean" && cmp -s "$HOSTS" "$DATA/hosts.clean" || exit 1
      echo 'hosts-boot-clean=1'; exit 0
    fi
    _full=$DATA/hosts.full
    hosts_source_valid "$_full" || { echo 'stage-blocked: 没有可确认的完整规则副本'; exit 1; }
    [ ! -L "$HOSTS" ] && { [ ! -e "$HOSTS" ] || [ -f "$HOSTS" ]; } || { echo 'stage-blocked: 模块目标不可确认'; exit 1; }
    if ! cmp -s "$_full" "$HOSTS"; then write_hosts "$_full" || exit 1; fi
    cmp -s "$_full" "$HOSTS" || exit 1
    if [ "$1" = boot-hosts ]; then echo 'hosts-boot-prepared=1'; else echo 'hosts-staged-for-reboot=1'; fi ;;
  fetch)
    # 只下载一个源（品牌规则等场景用）：已下载过就直接重建生效，不碰其他规则
    _id=$2
    [ -n "$_id" ] || { echo "✗ 缺少规则源编号，请刷新页面后再试"; exit 1; }
    _found=0; _need=0
    while IFS='|' read -r id en name url; do
      [ "$id" = "$_id" ] || continue
      _found=1
      case "$url" in
        builtin:*) echo "内置源无需下载，直接生效"; _need=1 ;;
        *)
          if [ -s "$LISTS/$_id.txt" ]; then
            echo "$name 已下载过，直接生效（要重新下载请用「下载最新规则」）"; _need=1
          else
            echo "下载 $name …"
            got=0
            for u in $(urls_for "$url"); do
              h=${u#*://}; h=${h%%/*}; printf '  %s … ' "$h"
              rm -f "$LISTS/$_id.tmp"
              if fetch "$u" "$LISTS/$_id.tmp" && valid_list "$LISTS/$_id.tmp" "$_id" && mv "$LISTS/$_id.tmp" "$LISTS/$_id.txt"; then
                echo 成功; got=1
                date '+%F' > "$DATA/lists/.$_id.date" 2>/dev/null; break
              else echo 失败; fi
            done
            rm -f "$LISTS/$_id.tmp"
            if [ $got = 1 ]; then _need=1
            else echo "✗ 下载失败，可稍后用首页「下载最新规则」重试"; fi
          fi ;;
      esac
      break
    done < "$CONF"
    # 编号对不上（比如刚被删掉）时明确报出来：以前什么都不下载却照样重建、输出 DONE，界面以为成功了
    [ "$_found" = 1 ] || { echo "✗ 没找到这个规则源，请刷新页面后再试"; exit 1; }
    # 没下到新东西就不重建（十几万条规则重建一次要十几秒），规则维持原样
    [ "$_need" = 1 ] || exit 1
    # 换源必须重新合并全部已启用源（规则是合并去重后的结果集），这一步无法只算一个源；
    # 但可以先告诉用户预计耗时，避免以为卡死
    _srcn=$(grep -c '^0\.0\.0\.0' "$HOSTS" 2>/dev/null)
    [ "${_srcn:-0}" -ge 50000 ] && echo "正在合并全部规则（当前 ${_srcn} 条，约 20~40 秒）…"
    build || { echo 'rebuild-failed'; exit 1; }
    # 与 rebuild 一致：禁止在暂停挂载、禁用或明确禁止挂载时强行挂载。
    if [ "${ADB_NO_MOUNT:-0}" = 1 ] || [ -f "$DATA/suspended" ] || [ -f "$DATA/disabled" ]; then
      echo 'apply-deferred'
    else
      mount_now || { echo 'hosts-candidate-pending=1'; echo 'mount-failed'; exit 1; }
      [ ! -f "$DATA/paused" ] || echo 'apply-deferred'
    fi
    echo "当前规则数：$(status_rules)"
    echo DONE ;;
  refresh)
    # 每日自动更新用：只下载 + 重建 + 就地刷新（不重挂，inode 不变时无缝生效）
    # 用独立临时日志，避免并发失败者截断仍在运行的更新日志。
    _refresh_log=$DATA/.auto-update.$$.log
    if sh "$SELF" update > "$_refresh_log" 2>&1; then
      mv -f "$_refresh_log" "$DATA/auto-update.log" || { echo '更新成功但日志保存失败' >&2; exit 1; }
      echo "done $(date '+%F %T')"
    else
      mv -f "$_refresh_log" "$DATA/auto-update.failure.log" || echo "日志保留在 $_refresh_log" >&2
      echo '更新失败，详情见 auto-update.failure.log' >&2
      exit 1
    fi
    ;;
  auto-time)
    if [ -f "$DATA/auto_update" ]; then
      echo enabled=1
      echo last=$(cat "$DATA/auto-last" 2>/dev/null || echo never)
    else
      echo enabled=0
    fi ;;

  custom)
    # 保存自定义源：入口 sync_custom 已做同步，这里报个数
    n=$(grep -c '^custom_' "$CONF" 2>/dev/null); n=${n:-0}
    echo "已保存 $n 个自定义源" ;;
  custom_add) # custom_add <base64 的「名称|链接」>：校验 + 查重 + 写入，输出 status= 和 id=
    [ "${_CS_MANIFEST_UNKNOWN:-0}" != 1 ] || { echo 'status=fail'; exit 1; }
    # 界面不再自己读写清单：查重和编号都在这里做，列表里看到的和实际生效的永远是同一条
    _l=$(printf '%s' "$2" | base64 -d 2>/dev/null | cs_norm)
    cs_parse "$_l"
    [ "$CS_OK" = 1 ] || { echo "status=invalid"; exit 0; }
    _anm=$CS_NM; _aurl=$CS_URL
    _cf=$DATA/custom_sources.txt
    _ex=0
    if [ -s "$_cf" ]; then
      _tmp=$DATA/.csync.$$
      cs_norm < "$_cf" > "$_tmp" 2>/dev/null
      while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        cs_parse "$line"
        [ "$CS_OK" = 1 ] && [ "$CS_URL" = "$_aurl" ] && _ex=1
      done < "$_tmp"
      rm -f "$_tmp"
    fi
    if [ "$_ex" = 1 ]; then
      cs_lookup "$_aurl"
      echo "status=exists"; echo "id=$CS_ID"; echo "name=$CS_NM"
      exit 0
    fi
    # 旧文件末尾没有换行时先补一个，免得新条目粘到上一行后面
    [ -s "$_cf" ] && [ -n "$(tail -c1 "$_cf" 2>/dev/null)" ] && echo >> "$_cf"
    printf '%s\n' "$_l" >> "$_cf" || { echo "status=fail"; exit 0; }
    sync_custom
    # 同步后配置里必须能找到这一条，否则界面拿着空编号去下载会提示成功
    if cs_lookup "$_aurl"; then echo "status=added"; echo "id=$CS_ID"; echo "name=$CS_NM"
    else echo "status=fail"; fi ;;
  custom_del) # custom_del <base64 链接或整行>：从清单删掉这一条；下载的规则文件由同步清理
    [ "${_CS_MANIFEST_UNKNOWN:-0}" != 1 ] || { echo 'status=fail'; exit 1; }
    _cf=$DATA/custom_sources.txt
    _tmp=$DATA/.csdel.$$
    printf '%s' "$2" | base64 -d > "$_tmp.raw" 2>/dev/null || { rm -f "$_tmp.raw"; echo 'status=fail'; exit 1; }
    tr -d '\r' < "$_tmp.raw" > "$_tmp.tr" && sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]*|[[:space:]]*/|/' < "$_tmp.tr" > "$_tmp.arg" || { rm -f "$_tmp.raw" "$_tmp.tr" "$_tmp.arg"; echo 'status=fail'; exit 1; }
    _l=$(cat "$_tmp.arg") || { rm -f "$_tmp.raw" "$_tmp.tr" "$_tmp.arg"; echo 'status=fail'; exit 1; }
    rm -f "$_tmp.raw" "$_tmp.tr" "$_tmp.arg"
    [ -n "$_l" ] || { echo 'status=fail'; exit 1; }
    [ -f "$_cf" ] || { echo "status=none"; exit 0; }
    _hit=0
    tr -d '\r' < "$_cf" > "$_tmp.raw" && sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/[[:space:]]*|[[:space:]]*/|/' < "$_tmp.raw" > "$_tmp" || { rm -f "$_tmp" "$_tmp.raw"; echo 'status=fail'; exit 1; }
    : > "$_tmp.keep" || { rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep"; echo 'status=fail'; exit 1; }
    while IFS= read -r line || [ -n "$line" ]; do
      [ -n "$line" ] || continue
      _del=0
      if [ "$line" = "$_l" ]; then _del=1
      else cs_parse "$line"; [ "$CS_OK" = 1 ] && [ "$CS_URL" = "$_l" ] && _del=1; fi
      if [ "$_del" = 1 ]; then _hit=1; else printf '%s\n' "$line" >> "$_tmp.keep" || { rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep"; echo 'status=fail'; exit 1; }; fi
    done < "$_tmp" || { rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep"; echo 'status=fail'; exit 1; }
    if [ "$_hit" != 1 ]; then rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep"; echo "status=none"; exit 0; fi
    chmod 600 "$_tmp.keep" && cp -p "$_cf" "$_tmp.backup" || { rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep" "$_tmp.backup"; echo 'status=fail'; exit 1; }
    mv -f "$_tmp.keep" "$_cf" || { rm -f "$_tmp" "$_tmp.raw" "$_tmp.keep" "$_tmp.backup"; echo 'status=fail'; exit 1; }
    _cs_restore=$_tmp.backup
    rm -f "$_tmp" "$_tmp.raw"
    _cs_delete_requested=1
    sync_custom
    rm -f "$_cs_restore"; _cs_restore=
    echo "status=deleted" ;;
  wl_save) # wl_save <base64 文本>：保存白名单并重新生成；顺手记下「这次明确新加的」条目
    # 强制拦截名单只让位给 whitelist.manual.txt 里记下的条目（见 build 第 3 步）。
    # 只记「新内容里有、旧内容里没有的」：老版本沿袭下来的默认域名、文本框里原有的条目
    # 都不算 —— 以前点一次「保存白名单」，整份名单都会被当成手动加的，把强制拦截压掉
    _ws=$(umask 077; mktemp -d "$DATA/.whitelist-stage.XXXXXXXX") || exit 1
    wl_stage_cleanup() {
      rm -f "$_ws/raw" "$_ws/norm" "$_ws/new" "$_ws/old" "$_ws/default" "$_ws/manual" "$_ws/known" "$_ws/disabled" "$_ws/m2" "$_ws/out"
      rmdir "$_ws" 2>/dev/null
    }
    wl_stage_fail() { echo "白名单准备失败，未提交；临时目录 $_ws" >&2; wl_stage_cleanup; exit 1; }
    printf '%s' "$2" | base64 -d 2>/dev/null > "$_ws/raw" || wl_stage_fail
    build_lock || wl_stage_fail
    wl_pending && { echo '白名单事务未完成，请人工核查' >&2; wl_stage_cleanup; exit 1; }
    wlnorm "$_ws/raw" > "$_ws/norm" && sort -u "$_ws/norm" > "$_ws/new" || wl_stage_fail
    : > "$_ws/old" && : > "$_ws/default" && : > "$_ws/manual" || wl_stage_fail
    if [ -e "$WL" ] || [ -L "$WL" ]; then
      [ -f "$WL" ] && [ ! -L "$WL" ] && wlnorm "$WL" > "$_ws/norm" && sort -u "$_ws/norm" > "$_ws/old" || wl_stage_fail
    fi
    if [ -e "$MODDIR/rules/whitelist.default" ] || [ -L "$MODDIR/rules/whitelist.default" ]; then
      [ -f "$MODDIR/rules/whitelist.default" ] && wlnorm "$MODDIR/rules/whitelist.default" > "$_ws/norm" && sort -u "$_ws/norm" > "$_ws/default" || wl_stage_fail
    fi
    if [ -e "$DATA/whitelist.manual.txt" ] || [ -L "$DATA/whitelist.manual.txt" ]; then
      [ -f "$DATA/whitelist.manual.txt" ] && [ ! -L "$DATA/whitelist.manual.txt" ] && sort -u "$DATA/whitelist.manual.txt" > "$_ws/manual" || wl_stage_fail
    fi
    cp "$_ws/old" "$_ws/known" || wl_stage_fail
    if [ -s "$_ws/new" ]; then
      if [ -s "$_ws/known" ]; then
        $AWK 'NR==FNR{k[$1]=1;next} !($1 in k)' "$_ws/known" "$_ws/new" >> "$_ws/manual" || wl_stage_fail
      else cat "$_ws/new" >> "$_ws/manual" || wl_stage_fail; fi
      $AWK 'NR==FNR{k[$1]=1;next} !($1 in k)' "$_ws/new" "$_ws/default" > "$_ws/disabled" || wl_stage_fail
    else cp "$_ws/default" "$_ws/disabled" || wl_stage_fail; fi
    sort -u "$_ws/manual" > "$_ws/m2" || wl_stage_fail
    if [ -s "$_ws/new" ]; then
      $AWK 'NR==FNR{k[$1]=1;next} ($1 in k)' "$_ws/new" "$_ws/m2" > "$_ws/out" || wl_stage_fail
    else : > "$_ws/out" || wl_stage_fail; fi
    [ -r "$MODDIR/scripts/whitelist_txn.sh" ] || wl_stage_fail
    . "$MODDIR/scripts/whitelist_txn.sh" || wl_stage_fail
    if ! wl_txn_commit "$_ws/raw" "$_ws/disabled" "$_ws/out"; then
      echo "白名单事务结果未确认；保留现场和输入 $_ws，请人工核查" >&2; exit 1
    fi
    wl_stage_cleanup || echo "白名单已提交，但临时目录清理未完成：$_ws" >&2
    build_unlock || { echo '白名单已提交，但重建锁未释放' >&2; exit 1; }
    build || { echo '白名单已保存，但规则生成失败' >&2; exit 1; }
    if [ "${ADB_NO_MOUNT:-0}" = 1 ] || [ -f "$DATA/suspended" ] || [ -f "$DATA/disabled" ]; then
      echo 'apply-deferred'
    else
      mount_now || { echo '白名单已保存，但挂载失败'; echo 'hosts-candidate-pending=1'; exit 1; }
      [ ! -f "$DATA/paused" ] || echo 'apply-deferred'
    fi
    echo "Rules: $(status_rules)" ;;
  forceblock)
    # forceblock <域名...>：加入强制拦截名单，优先级高于白名单/例外
    _fb=$DATA/force_block.txt
    mkdir -p "$DATA"
    shift
    for _d in "$@"; do
      case "$_d" in ''|*[!a-z0-9.-]*) continue ;; esac
      grep -qxF "$_d" "$_fb" 2>/dev/null || echo "$_d" >> "$_fb"
    done
    sort -u "$_fb" -o "$_fb" 2>/dev/null
    sh "$SELF" rebuild >/dev/null 2>&1
    echo "forced=$(grep -c . "$_fb" 2>/dev/null || echo 0)" ;;
  forceblock-list)
    cat $DATA/force_block.txt 2>/dev/null ;;
  forceblock-clear)
    : > $DATA/force_block.txt; sh "$SELF" rebuild >/dev/null 2>&1; echo ok ;;
  home)
    # 首页专用：把 status + 暂态 + 统计 一次输出完。
    # 管理器执行 WebUI 命令是串行的，首屏发 4 条要排队 4 次，实测合计约 0.5 秒（真机更久），
    # 数值就是「慢慢弹出来」。合成一条后只剩 1 次往返。
    [ -f $DATA/disabled ] && echo enabled=0 || echo enabled=1
    low_detect_on && echo lowdetect=1 || echo lowdetect=0
    echo rules=$(status_rules)
    echo live=$(status_count /system/etc/hosts)
    _first=; if IFS= read -r _first < /system/etc/hosts 2>/dev/null || [ -n "$_first" ]; then
      case "$_first" in '# ksu_adblock'*) echo active=1 ;; *) echo active=0 ;; esac
    elif [ -r /system/etc/hosts ] && [ ! -s /system/etc/hosts ]; then echo active=0
    else echo active=unknown; fi
    if grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null; then echo mounted=1; else echo mounted=0; fi
    hosts_match_status
    hosts_prepared_status
    hosts_mount_hint
    printf 'hosts_off_next_boot=%s\n' "$(boot_off_status)"
    if manager_hosts_can_stage; then echo hosts_manager_can_stage=1; else echo hosts_manager_can_stage=0; fi
    echo cap=$(cat $DATA/cap 2>/dev/null || echo 200000)
    echo updated=$(cat $DATA/last_update 2>/dev/null || echo never)
    [ -f $DATA/auto_update ] && echo auto=1 || echo auto=0
    if fgwatch_live; then echo watcher=1; else echo watcher=0; fi
    [ -f $DATA/paused ] && echo paused=1 || echo paused=0
    if [ -f "$DATA/suspended" ]; then
      _u=$(cat "$DATA/suspend.until" 2>/dev/null); _now=$(date +%s)
      _left=0; _valid=1
      case "${_u:-x}" in ''|*[!0-9]*) _left=0; _valid=0 ;; *) _left=$(( _u - _now )) ;; esac
      [ "$_left" -lt 0 ] && _left=0
      echo suspended=1; echo left=$_left; echo valid=$_valid
    else echo suspended=0; echo left=0; echo valid=1; fi
    echo st_total=$(cat $DATA/stats/total 2>/dev/null || echo 0)
    echo st_skips=$(cat $DATA/stats/skips 2>/dev/null || echo 0)
    # 一次顺序扫描同时统计行数、今天及末 30 行；每次都读实时文件。
    if [ ! -e "$DATA/stats/days.log" ] && [ ! -L "$DATA/stats/days.log" ]; then
      echo st_today=0; echo st_days=; echo st_days_rows=0
    elif _stats=$($AWK -v d="$(date +%F)" '
      { if ($0 != "") rows++; if ($1 == d) today=$2; line[NR % 30]=$0 }
      END {
        printf "st_today=%s\n", today == "" ? "0" : today
        printf "st_days="
        start=NR-29; if (start<1) start=1
        for (i=start; i<=NR; i++) { s=line[i % 30]; gsub(/ /, ":", s); printf "%s;", s }
        printf "\nst_days_rows=%d\n", rows
      }' "$DATA/stats/days.log" 2>/dev/null); then
      printf '%s\n' "$_stats"
    else
      echo st_today=unknown; echo st_days=unknown; echo st_days_rows=unknown
    fi ;;
  status-desc)
    # 把运行状态写回 module.prop 的 description，管理器模块页可直接看到
    # （XGuard 也是这么做的；只改 description 行，失败不影响任何功能）
    _p=$MODDIR/module.prop
    [ -f "$_p" ] || exit 0
    _r=$(cnt '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _r=${_r:-0}
    [ "$_r" -gt 0 ] || _r=$(count_rules)
    _u=$(cat $DATA/last_update 2>/dev/null || echo "从未")
    _s=已关闭
    # 临时暂停（suspend）：真正卸了挂载，优先级最高 —— 以前完全没处理，
    # 用户在 WebUI 点了暂停，KSU 模块页仍显示「已生效」（用户反馈不同步）
    if [ -f "$DATA/suspended" ]; then
      _left=0; _su_valid=1
      _u2=$(cat "$DATA/suspend.until" 2>/dev/null)
      case "${_u2:-x}" in ''|*[!0-9]*) _left=0; _su_valid=0 ;; *) _left=$(( _u2 - $(date +%s) )) ;; esac
      [ "$_left" -lt 0 ] && _left=0
      if [ "$_su_valid" = 0 ]; then
        _s=已暂停·截止时间未知
      elif [ "$_left" -ge 60 ]; then
        _s="已暂停·$(( (_left + 59) / 60 )) 分钟后自动恢复"
      elif [ "$_left" -gt 0 ]; then
        _s="已暂停·${_left} 秒后自动恢复"
      else
        # 到期但 suspended 标记还在 = 恢复没有确认成功（可能挂载归属未知被拒绝）。
        # 不能写「即将恢复」，否则用户在模块页以为马上会好，实际一直停着。
        _s=已暂停·已到恢复时间，尚未确认恢复
      fi
    elif [ -f "$DATA/paused" ] && [ ! -f "$DATA/disabled" ]; then
      _s=已暂停·排除应用前台
    fi
    if [ -f "$DATA/disabled" ]; then
      _s=已关闭·拦截未启用
    elif low_detect_on; then
      _s=已开启·低检测（不挂载 hosts）
    elif [ "$_s" = "已关闭" ]; then
      if [ -s "$DATA/hosts.full" ] && cmp -s /system/etc/hosts "$DATA/hosts.full"; then
        _s=规则内容一致
      else
        _s=状态待确认
      fi
    fi
    _d="净网 · 去广告｜$_s · 规则 $_r 条｜更新 $_u｜点「打开」进 WebUI 自检与更新"
    # 写 module.prop 必须原子：以前是 `cat 临时文件 > module.prop`，先截断再写。
    # 软重启/断电/并发读正好撞上这一刻，module.prop 就是空的 → 管理器读不到 id
    # → 模块从 KernelSU 列表里「消失」（用户反馈升级 106 后软重启丢模块，与此吻合）。
    # 现在写到同目录临时文件、校验内容完整（有 id= 且非空）再用 mv 原子替换；
    # 任何一步失败都保留原文件，绝不写坏。
    _tmp=$_p.tmp.$$
    if $AWK -v d="$_d" 'BEGIN{done=0} /^description=/{print "description=" d; done=1; next} {print} END{if(!done) print "description=" d}' "$_p" > "$_tmp" 2>/dev/null &&
       [ -s "$_tmp" ] && grep -q '^id=' "$_tmp" 2>/dev/null &&
       grep -q '^version=' "$_tmp" 2>/dev/null; then
      if mv -f "$_tmp" "$_p" 2>/dev/null; then
        chmod 644 "$_p" 2>/dev/null
        # 留一份完好的备份：post-fs-data.sh 发现 module.prop 被写坏时会拿它恢复
        cp -f "$_p" "$_p.bak" 2>/dev/null
      else
        rm -f "$_tmp"
      fi
    else
      rm -f "$_tmp"
    fi
    echo "desc=$_d" ;;
  owner)
    # 只读：查域名归属（中文说明）。仅作界面标注，不参与拦截/放行。
    # 输出：owner=<中文说明> 或 owner=unknown；domain=<规范化域名>
    d=$(printf '%s' "${2:-}" | tr 'A-Z' 'a-z')
    case "$d" in ''|*[!a-z0-9.-]*) echo 'owner=unknown'; echo 'domain='; exit 1 ;; esac
    _of=$MODDIR/rules/domain_owner.txt
    _o=unknown
    if [ -f "$_of" ] && [ ! -L "$_of" ] && [ -r "$_of" ]; then
      _o=$($AWK -v d="$d" '
        BEGIN { best=""; bestlen=-1 }
        {
          line=$0; sub(/[ \t]+$/,"",line)
          if (line=="" || line ~ /^#/) next
          tab=index(line,"\t")
          if (tab<=1) next
          dom=substr(line,1,tab-1); lab=substr(line,tab+1)
          if (lab=="") next
          # 后缀回溯：d 本身或其上级域名等于 dom 就算命中；取最长匹配。
          t=d
          while (1) {
            if (t==dom && length(t)>bestlen) { best=lab; bestlen=length(t) }
            p=index(t,".")
            if (p==0) break
            t=substr(t,p+1)
          }
        }
        END { if (best=="") print "unknown"; else print best }' "$_of" 2>/dev/null) || _o=unknown
    fi
    echo "domain=$d"
    echo "owner=$_o"
    exit 0 ;;
  suspects)
    # 只读：疑似域名列表 = 观察器记录里「未命中规则」的域名，附归属标注。
    # 不自动加入任何名单；输出格式：域名|是否命中规则(0/1)|次数|归属
    # 复用 observe.sh 的 top 输出，不改其格式。
    _n=${2:-30}
    case "$_n" in ''|*[!0-9]*) _n=30 ;; esac
    [ "$_n" -le 200 ] || _n=200
    _top=$(sh "$MODDIR/scripts/observe.sh" top 200 2>/dev/null) || _top=
    _of=$MODDIR/rules/domain_owner.txt
    while IFS='|' read -r _sd _sb _sc; do
      [ -n "$_sd" ] || continue
      case "$_sd" in *[!a-z0-9.-]*) continue ;; esac
      _so=unknown
      if [ -f "$_of" ] && [ ! -L "$_of" ] && [ -r "$_of" ]; then
        _so=$($AWK -v d="$_sd" '
          BEGIN { best=""; bestlen=-1 }
          { line=$0; sub(/[ \t]+$/,"",line)
            if (line=="" || line ~ /^#/) next
            tab=index(line,"\t"); if (tab<=1) next
            dom=substr(line,1,tab-1); lab=substr(line,tab+1); if (lab=="") next
            t=d
            while (1) { if (t==dom && length(t)>bestlen) { best=lab; bestlen=length(t) }
              p=index(t,"."); if (p==0) break; t=substr(t,p+1) } }
          END { print (best=="" ? "unknown" : best) }' "$_of" 2>/dev/null) || _so=unknown
      fi
      printf '%s|%s|%s|%s\n' "$_sd" "${_sb:-0}" "${_sc:-0}" "$_so"
    done <<EOF
$_top
EOF
    exit 0 ;;
  repair)  # 一键修复：只处理「能验证结果」的确定故障；仅品牌源下载失败时才联网，不改用户数据
    mount_clear_or_own || { echo '修复失败：挂载归属未知，未修改配置或挂载' >&2; exit 1; }
    # 原则：每一项都必须「先发现问题 → 修 → 再验证」，验证通过才算修好。
    # 以前 guard ensure 只要退出码是 0 就计入修复，导致自检明明全绿、
    # 一键修复还是报「已修复 1 项」（用户反馈两功能互相矛盾）。
    _fixed=0; _probe=0; _fail=0
    # 1) hosts 没挂上 → 重新挂，并回读确认。
    #    但用户主动「关闭拦截」或「临时暂停」时不该挂 —— 那不是故障，是用户的意图。
    if low_detect_on; then
      :
    elif [ -f "$DATA/disabled" ] || [ -f "$DATA/suspended" ] || [ -f "$DATA/paused" ]; then
      :
    elif ! grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null; then
      _probe=$((_probe+1))
      _MOUNT_FORCE=1; mount_now >/dev/null 2>&1
      if grep -q ' /system/etc/hosts ' /proc/mounts 2>/dev/null; then echo "fixed=mount"; _fixed=$((_fixed+1)); else echo "fail=mount"; _fail=$((_fail+1)); fi
    fi
    # 2) 规则副本为空或过少 → 用已下载的源离线重建，并回读条数
    _n=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _n=${_n:-0}
    if [ "$_n" -lt 10 ]; then
      _probe=$((_probe+1))
      # Never momentarily enable blocking to recover a missing copy.
      [ -e "$DATA/disabled" ] || ADB_NO_MOUNT=1 sh "$SELF" rebuild >/dev/null 2>&1
      _n=$(grep -c '^0\.0\.0\.0' "$DATA/hosts.full" 2>/dev/null); _n=${_n:-0}
      if [ "$_n" -ge 10 ]; then echo "fixed=rebuild($_n)"; _fixed=$((_fixed+1)); else echo "fail=rebuild"; _fail=$((_fail+1)); fi
    fi
    # 2b) 上次「按品牌」已保存开关但品牌源未下载成功：只重试该源，成功后重建并回读。
    _bf="$DATA/brand.fetch.pending"
    if [ -f "$_bf" ] && [ ! -L "$_bf" ]; then
      _bid=$(sed -n '1p' "$_bf" 2>/dev/null)
      case "$_bid" in xiaomi|huawei|oppo|vivo|samsung) ;;
        *) echo 'fail=brand-pending（品牌源记录异常，未自动下载）'; _fail=$((_fail+1)); _bid= ;;
      esac
      if [ -n "$_bid" ]; then
        _probe=$((_probe+1))
        _out=$(sh "$SELF" fetch "$_bid" 2>&1); _rc=$?
        case "$_out" in *'✗ 下载失败'*) _rc=1 ;; esac
        case "$_out" in *'DONE'*) ;; *) _rc=1 ;; esac
        if [ "$_rc" = 0 ]; then
          rm -f "$_bf" || echo '警告：修复成功但品牌待修复记录清理失败' >&2
          echo "fixed=brand($_bid)"; _fixed=$((_fixed+1))
        else
          echo "fail=brand($_bid)：仍无法下载或生成规则，请检查网络后重试"
          _fail=$((_fail+1))
        fi
      fi
    fi
    # 3) 守护进程：先查真实状态，没跑才拉起，拉起后再查一次
    if [ -x "$MODDIR/scripts/guard.sh" ]; then
      _g=$(sh "$MODDIR/scripts/guard.sh" status 2>/dev/null | sed -n 's/^guard=//p' | head -n1)
      if [ "$_g" != "1" ]; then
        _probe=$((_probe+1))
        sh "$MODDIR/scripts/guard.sh" ensure >/dev/null 2>&1
        sleep 1
        _g=$(sh "$MODDIR/scripts/guard.sh" status 2>/dev/null | sed -n 's/^guard=//p' | head -n1)
        if [ "$_g" = "1" ]; then echo "fixed=guard"; _fixed=$((_fixed+1)); else echo "fail=guard"; _fail=$((_fail+1)); fi
      fi
    fi
    # 4) 无法安全区分死锁与尚未写 PID 的活锁，不在修复中删除。
    if [ -d "$DATA/update.lock" ]; then
      _probe=$((_probe+1)); echo 'fail=update-lock（请确认所有更新进程已停止后手动清理）'; _fail=$((_fail+1))
    fi
    echo "probed=$_probe"
    echo "repaired=$_fixed"
    echo "failed=$_fail"
    if [ "$_fail" -gt 0 ] && [ "$_fixed" -gt 0 ]; then
      echo "已修复 $_fixed 项，另有 $_fail 项修复失败（见上面 fail= 行）"
    elif [ "$_fail" -gt 0 ]; then
      echo "发现 $_fail 项问题但修复失败，见上面 fail= 行"
    elif [ "$_fixed" -gt 0 ]; then
      echo "已修复 $_fixed 项，建议再跑一次自检确认"
    else
      echo "没有发现需要修复的问题（和自检结果一致）"
    fi
    echo DONE ;;
  conflicts)
    # 找「同样会改 /system/etc/hosts」的模块。同时启用会互相覆盖：
    # 后挂的赢，表现为「规则数正常但广告还在」，很难排查。
    #
    # 三层判断，任一层命中都算：
    #   ① 运行时证据：/proc/mounts 里 /system/etc/hosts 的源不是我们 → 铁证
    #   ② 静态证据：模块目录里有 ≥100 条规则的 hosts 类文件
    #   ③ 名称证据：模块 id/名称带 hosts/adblock/净网/去广告 等字样
    #      （这类模块常在开机时才生成 hosts，光看文件会漏）
    _hits=""
    _mods=${MODULES_DIR:-/data/adb/modules}

    # ---- ① + ② + ③ ----
    # ① 运行时挂载在末尾统一取（while 会开子 shell，放这里取不到值）
    for _m in "$_mods"/*; do
      [ -d "$_m" ] || continue
      _id=${_m##*/}
      [ "$_id" = "ksu_adblock" ] && continue
      _mid=$(grep -m1 '^id=' "$_m/module.prop" 2>/dev/null | cut -d= -f2)
      [ "$_mid" = "ksu_adblock" ] && continue
      case "$_m" in *ksu_adblock*) continue ;; esac
      [ -f "$_m/disable" ] && continue
      [ -f "$_m/remove" ] && continue

      _nm=$(grep -m1 '^name=' "$_m/module.prop" 2>/dev/null | cut -d= -f2)
      _nm=${_nm:-$_id}

      # ② 找 hosts 类文件：文件名含 hosts，最多两层，≥100 条规则
      _n=0
      _f=$(find "$_m" -maxdepth 3 -type f \( -iname '*hosts*' -o -iname 'Host' -o -iname 'all' \) \
             -size +2k 2>/dev/null | head -20 | while IFS= read -r _c; do
             _k=$(grep -vcE '^[[:space:]]*(#|$)' "$_c" 2>/dev/null); _k=${_k:-0}
             if [ "$_k" -ge 100 ]; then echo "$_k|$_c"; break; fi
           done)
      case "$_f" in
        # ⚠ mksh 坑：${x%%|*} 里的 | 不加引号会被当成「或」，结果把整个字符串剥空。
        # 必须写成 ${_f%%"|"*}
        *'|'*) _n=${_f%%"|"*} ;;
      esac

      # ③ 名称启发：这类模块开机才生成 hosts，文件可能是空的
      _sus=0
      case "$_id $_nm $_mid" in
        *[Hh]osts*|*[Aa]d[Bb]lock*|*[Aa]d[Aa]way*|*[Aa]d[Gg]uard*|*[Aa]d[Bb]yby*|*净网*|*去广告*|*广告*)
          _sus=1 ;;
      esac

      if [ "${_n:-0}" -ge 100 ]; then
        _hits="${_hits}mod=$_id|${_nm}|${_n}
"
      elif [ "$_sus" = 1 ]; then
        _hits="${_hits}mod=$_id|${_nm}|name
"
      fi
    done

    # 合并运行时命中（上面的 while 在子 shell 里，需要重跑一次取结果）
    # 只认「看起来像模块/文件」的源：排除 /dev/block/* 这类块设备，
    # 否则 proot / 容器环境里宿主自己的 /etc/hosts 挂载会被误报成冲突。
    _live=$(grep -E ' /(system/)?etc/hosts ' /proc/mounts 2>/dev/null | awk '{print $1}' | \
            grep -v -e ksu_adblock -e "$DATA" -e '^/dev/block/' -e '^/dev/root' 2>/dev/null | \
            grep -E '^(/data/|/storage/|/sdcard/|/mnt/)' 2>/dev/null | head -5)
    _liveout=""
    if [ -n "$_live" ]; then
      printf '%s\n' "$_live" | while IFS= read -r _src; do
        [ -n "$_src" ] || continue
        echo "live=$_src"
      done > /tmp/.ksu_conf_$$ 2>/dev/null
      _liveout=$(cat /tmp/.ksu_conf_$$ 2>/dev/null); rm -f /tmp/.ksu_conf_$$
    fi

    if [ -n "$_hits" ] || [ -n "$_liveout" ]; then
      echo conflict=1
      [ -n "$_liveout" ] && printf '%s\n' "$_liveout"
      [ -n "$_hits" ] && printf '%s' "$_hits"
    else
      echo conflict=0
    fi ;;
  check)
    d=$(echo "$2" | tr 'A-Z' 'a-z')
    case "$d" in ''|*[!a-z0-9.-]*) echo 'UNKNOWN'; exit 1 ;; esac
    [ -f "$HOSTS" ] && [ -r "$HOSTS" ] || { echo 'UNKNOWN'; exit 1; }
    # 结果仅反映模块文件里的精确规则，不代表系统实际解析或网络请求被拦截。
    grep -qxF "0.0.0.0 $d" "$HOSTS" 2>/dev/null; _check_rc=$?
    case "$_check_rc" in 0) echo BLOCKED ;; 1) echo ALLOWED ;; *) echo UNKNOWN; exit 1 ;; esac ;;
  probe)
    # 父进程收到终止时转发给自己的 worker；等待结束前不复用其 PID。
    _probe_child=
    trap '[ -z "$_probe_child" ] || kill -TERM "$_probe_child" 2>/dev/null; exit 1' HUP INT TERM
    ( # 子 shell 的清理 trap 不覆盖主进程既有的锁 trap
    echo "正在测试下载线路（并行，每条最多 8 秒）…"
    _P=$(mktemp -d "$DATA/.probe.XXXXXXXX") || exit 1
    _i=0; _probe_pids=
    probe_cleanup() {
      _n=1
      while [ "$_n" -le "$_i" ]; do
        rm -f "$_P/$_n" 2>/dev/null
        _n=$((_n+1))
      done
      rm -f "$_P/all" "$_P/sorted" "$_P/matches" "$_P/mirrors" "$_P/hosts" "$_P/good" 2>/dev/null
      rmdir "$_P" 2>/dev/null
    }
    trap 'probe_cleanup' EXIT
    trap 'exit 1' HUP INT TERM
    for u in https://raw.githubusercontent.com/ https://hagezi-mirror.dnsbunker.org/ \
             https://cdn.jsdelivr.net/ https://fastly.jsdelivr.net/ https://gcore.jsdelivr.net/ \
             https://testingcf.jsdelivr.net/ https://gitlab.com/ https://codeberg.org/ \
             https://anti-ad.net/ https://adaway.org/ \
             $(grep -v '^#' "$DATA/mirrors.txt" 2>/dev/null); do
      _i=$((_i+1))
      ( probe_one "$u" > "$_P/$_i" 2>/dev/null ) &
      _probe_pids="$_probe_pids $!"
    done
    _probe_failed=0
    for _pid in $_probe_pids; do wait "$_pid" || _probe_failed=1; done
    [ "$_probe_failed" = 0 ] || { echo '测速任务未完整结束，保留旧线路' >&2; exit 1; }
    : > "$_P/all" || exit 1
    _n=1
    while [ "$_n" -le "$_i" ]; do
      [ -s "$_P/$_n" ] || exit 1
      cat "$_P/$_n" >> "$_P/all" || exit 1
      _n=$((_n+1))
    done
    sort -t'|' -k2,2 -k3,3n "$_P/all" > "$_P/sorted" || exit 1
    cat "$_P/sorted" || exit 1
    grep '|正常|' "$_P/sorted" > "$_P/matches"; _rc=$?
    [ "$_rc" -le 1 ] || exit 1
    grep -v '^raw.githubusercontent.com|' "$_P/matches" > "$_P/mirrors"; _rc=$?
    [ "$_rc" -le 1 ] || exit 1
    cut -d'|' -f1 "$_P/mirrors" > "$_P/hosts" || exit 1
    head -n 6 "$_P/hosts" > "$_P/good" || exit 1
    if [ -s "$_P/good" ]; then
      # -T 防止目标恰好是目录时 mv 把文件移入目录并误报成功。
      [ ! -L "$DATA/good_hosts" ] && [ ! -d "$DATA/good_hosts" ] || exit 1
      mv -f -T "$_P/good" "$DATA/good_hosts" || exit 1
      echo "已记住最快的线路，下次更新优先使用。"
    else
      echo "没有任何线路连通：请检查网络 / VPN；也可以把规则文件放进 /sdcard/AdBlock/ 离线导入。"
    fi
    echo DONE ) &
    _probe_child=$!
    wait "$_probe_child"; _probe_rc=$?
    _probe_child=
    trap 'exit 1' HUP INT TERM
    exit "$_probe_rc" ;;
  urls) urls_for "$2" ;;
  update)
    # update         = 全量更新（重新下载所有源，用户明确要求时才跑）
    # update quick   = 增量更新（跳过今天已下载过的源）
    QUICK=0
    [ "${2:-}" = "quick" ] && QUICK=1
    echo "正在更新规则…"
    if [ -n "$CURL" ]; then echo "下载工具：curl"
    elif [ -n "$BB" ] && $BB --list 2>/dev/null | grep -qx wget; then echo "下载工具：busybox wget"
    elif command -v wget >/dev/null 2>&1; then echo "下载工具：wget"
    else echo "⚠ 未找到 curl / wget，无法联网下载（可把规则文件放进 /sdcard/AdBlock/ 后点「重新生成」）"; fi
    ok=0; tried=0; skipped=0; missing=0; _fn=''
    _today=$(date '+%F')
    : > "$DATA/update.miss"
    while IFS='|' read -r id en name url; do
      case "$id" in ''|'#'*) continue;; esac
      [ "$en" = 1 ] || continue
      [ "$url" = "-" ] && continue
      # 内置源（builtin: 前缀）不联网，跳过，避免被当成 URL 下载报「失败」
      case "$url" in builtin:*) continue ;; esac
      # 只有用户明确选了「快速更新」才跳过今天已下载过的源；
      # 默认全量更新永远重新下载，由用户自己决定要不要更新
      _stamp=$DATA/lists/.$id.date
      if [ "$QUICK" = 1 ] && [ -s "$LISTS/$id.txt" ] && [ ! -L "$LISTS/$id.txt" ] && [ "$(cat "$_stamp" 2>/dev/null)" = "$_today" ] && valid_list "$LISTS/$id.txt" "$id"; then
        skipped=$((skipped+1)); continue
      fi
      tried=$((tried+1)); echo "$name"; got=0
      for u in $(urls_for "$url"); do
        h=${u#*://}; h=${h%%/*}; printf '  %s … ' "$h"
        rm -f "$LISTS/$id.tmp"
        if fetch "$u" "$LISTS/$id.tmp" && valid_list "$LISTS/$id.tmp" "$id" && mv "$LISTS/$id.tmp" "$LISTS/$id.txt"; then
          echo 成功; got=1; ok=$((ok+1))
          date '+%F' > "$DATA/lists/.$id.date" 2>/dev/null; break
        else echo 失败; fi
      done
      rm -f "$LISTS/$id.tmp"
      if [ $got = 0 ]; then
        if [ -f "$LISTS/$id.txt" ] && [ ! -L "$LISTS/$id.txt" ] && valid_list "$LISTS/$id.txt" "$id"; then
          echo "  ✗ 下载失败，沿用已验证的缓存"
        else
          echo "  ✗ 下载失败且无有效缓存"; _fn="$_fn「$name」"; missing=$((missing+1))
        fi
      fi
    done < "$UPDATE_CFG_COPY"
    if [ "$skipped" -gt 0 ]; then
      echo ""
      echo "另有 $skipped 个源今天已下载过，快速更新已跳过它们。"
    fi
    if [ $tried -gt 0 ] && [ $ok -lt $tried ]; then
      echo ""
      echo "本次 $tried 个源中 $ok 个成功，$((tried-ok)) 个失败。"
    fi
    if [ $tried -gt 0 ] && [ $ok -eq 0 ]; then
      # 带上失败的源名：只更新一个自定义源时，光写「全部下载失败」看上去像所有规则都坏了
      echo "全部下载失败${_fn:+：}$_fn。可以尝试："
      echo " 1) 换网络，或开/关 VPN 后重试"
      echo " 2) 在 $DATA/mirrors.txt 里添加 GitHub 代理前缀（每行一个）"
      echo " 3) 把规则文件放进 /sdcard/AdBlock/（.txt），再点「重新生成」"
      echo " 4) 检查手机时间是否正确（当前 $(date '+%F %T')）"
      echo 'UPDATE_FAILED: 下载失败'; exit 1
    fi
    if [ "$missing" -gt 0 ]; then
      echo "UPDATE_FAILED: 已启用的来源没有有效缓存${_fn}；保留上一份完整规则"
      exit 1
    fi
    # 留存更新前的规则，全部下载失败时不覆盖旧备份。
    if hosts_source_valid "$DATA/hosts.full" && [ ! -f "$DATA/disabled" ]; then
      if build_target_state "$DATA/hosts.prev" >/dev/null; then
        _prev=$(umask 077; mktemp "$DATA/.hosts-prev.XXXXXXXX") || exit 1
        if cp "$DATA/hosts.full" "$_prev" && chmod 644 "$_prev" && mv -fT "$_prev" "$DATA/hosts.prev"; then
          :
        else
          rm -f "$_prev"; echo 'UPDATE_FAILED: 无法安全备份规则'; exit 1
        fi
      else
        echo 'UPDATE_FAILED: 备份目标不可确认'; exit 1
      fi
    fi
    build || { echo 'UPDATE_FAILED: 规则生成失败'; exit 1; }
    if [ "${ADB_NO_MOUNT:-0}" = 1 ] || [ -f "$DATA/suspended" ] || [ -f "$DATA/disabled" ]; then
      echo 'apply-deferred'
    else
      mount_now || { echo 'hosts-candidate-pending=1'; echo 'UPDATE_FAILED: 挂载失败'; exit 1; }
      [ ! -f "$DATA/paused" ] || echo 'apply-deferred'
    fi
    echo "当前规则数：$(status_rules)"
    sh "$SELF" status-desc >/dev/null 2>&1
    [ "$ok" -gt 0 ] && date '+%F %T' > "$DATA/last_update"
    date '+%F %T' > "$DATA/auto-last"
    [ "${ADB_AUTO_UPDATE:-0}" = 1 ] && date +%s > "$DATA/last_auto_ts"
    echo DONE ;;
  *) echo "usage: adblock.sh urls|probe|brand|appwatch|status|home|enable|disable|auto|pause|resume|rollback|rebuild|mount|stage-hosts|fetch|conflicts|status-desc|custom|custom_add|custom_del|wl_save|forceblock|forceblock-list|forceblock-clear|refresh|auto-time|sources|source_set|check|update|suspend|unsuspend|suspend-status|repair|owner|suspects|lowdetect" ;;
esac
