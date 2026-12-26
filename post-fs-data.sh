#!/system/bin/sh
# Boot safety v1: a single record, not the legacy boot_id/boot_count files.
# Invocation: no arguments on boot; "reset" after boot_completed. A missing
# record establishes a baseline, not a failed boot. Unknown state fails closed.
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock
RECORD=$DATA/boot-safety.v1
# 按本次开机 ID 命名的锁：上一轮被强杀/断电留下的锁不会挡住这次开机。
# 同时检查旧固定名 boot-safety.lock；存在则拒绝（可能仍有旧进程在写）。
LOCK_OLD=$DATA/boot-safety.lock
case "$#:$1" in 0:|1:reset|1:status) ;; *) exit 2 ;; esac

private_dir() {
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  _mode=$(stat -c '%u:%a' "$1" 2>/dev/null) || return 1
  case "$_mode" in 0:[0-7][0145][0145]) return 0 ;; *) return 1 ;; esac
}
# 旧版本没有目录权限硬门槛；权限稍宽（0775/0777）时先尝试收紧，
# 不能因此让开机脚本直接退出、连 hosts 准备和挂载都不做。
ensure_private_dir() {
  private_dir "$1" && return 0
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  _emeta=$(stat -c '%u:%a' "$1" 2>/dev/null) || _emeta=
  case "$_emeta" in
    0:*) chmod go-w "$1" 2>/dev/null || : ;;
  esac
  private_dir "$1"
}
uuid_ok() {
  printf '%s\n' "$1" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
}
# Produce an identity and read the value. A single hard link and private
# permissions rule out shared files and non-root writes in a trusted directory.
read_record() {
  R_STATE=absent; R_BOOT=; R_COUNT=
  [ ! -L "$RECORD" ] || return 1
  [ -e "$RECORD" ] || return 0
  [ -f "$RECORD" ] && [ -r "$RECORD" ] || return 1
  _meta=$(stat -c '%u:%a:%h:%d:%i:%s:%Y:%Z' "$RECORD" 2>/dev/null) || return 1
  case "$_meta" in 0:600:1:*) ;; *) return 1 ;; esac
  _size=$(stat -c '%s' "$RECORD" 2>/dev/null) || return 1
  [ "$_size" = 39 ] || return 1
  _line=$(cat "$RECORD" 2>/dev/null) || return 1
  R_BOOT=${_line% *}; R_COUNT=${_line##* }
  uuid_ok "$R_BOOT" || return 1
  case "$R_COUNT" in 0|1|2|3) ;; *) return 1 ;; esac
  [ "$_line" = "$R_BOOT $R_COUNT" ] || return 1
  _sum=$(cksum "$RECORD" 2>/dev/null) || return 1
  R_STATE=$_meta:$_sum
}
if ! ensure_private_dir "$DATA"; then
  # 权限修正失败不阻断 boot-safety 记录与 hosts 准备；记录状态未知时
  # boot-safety 会按未知失败保护，但不再一刀切跳过整个开机流程。
  echo 'post-fs-data: 数据目录权限较宽，继续最小化启动' >&2
fi
if ! ensure_private_dir "$MODDIR"; then
  # 模块在 /data/adb/modules 下由管理器解压，某些管理器会得到 0775/0777。
  # 收紧失败不应让整个开机流程退出；能力不足只影响状态记录，不影响挂载。
  echo 'post-fs-data: 模块目录权限较宽，继续开机检查' >&2
fi
BID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || exit 1
uuid_ok "$BID" || exit 1
LOCK=$DATA/boot-safety.lock.$BID
# 旧版在开机时用 module.prop.bak 自愈被运行期写坏的 module.prop；
# 152 重构启动脚本时丢了这段，但 adblock.sh 的 status-desc 仍在重写它。
# 管理器读不到 id 会把模块从列表里丢掉，所以这里恢复最小自愈：
# 只读已存在的普通备份，只填补/恢复相同 id，绝不跟随符号链接。
_mp=$MODDIR/module.prop
_mpb=$MODDIR/module.prop.bak
if [ ! -f "$_mp" ] || [ -L "$_mp" ] || ! grep -q '^id=' "$_mp" 2>/dev/null; then
  if [ -f "$_mpb" ] && [ ! -L "$_mpb" ] && grep -q '^id=' "$_mpb" 2>/dev/null; then
    _mptmp=$(umask 077; mktemp "$MODDIR/.module.prop.XXXXXXXX") || _mptmp=
    if [ -n "$_mptmp" ] && cat "$_mpb" > "$_mptmp" 2>/dev/null &&
       grep -q '^id=' "$_mptmp" 2>/dev/null && chmod 644 "$_mptmp" &&
       mv -fT "$_mptmp" "$_mp" 2>/dev/null; then
      :
    else
      [ -z "$_mptmp" ] || rm -f "$_mptmp"
    fi
  fi
fi
# Unknown records are rejected before even attempting the cooperative lock.
read_record || exit 1
if [ "$1" = status ]; then
  if [ "$R_STATE" = absent ]; then echo 'boot_safety=uninitialized'
  elif [ "$R_BOOT" != "$BID" ]; then echo 'boot_safety=previous-boot'
  else echo 'boot_safety=current'; echo "boot_safety_count=$R_COUNT"; fi
  exit 0
fi
if [ "$1" = reset ]; then
  [ "$R_STATE" != absent ] && [ "$R_BOOT" = "$BID" ] || exit 1
fi
# 旧固定名存在则拒绝（旧版本并发）；本轮 boot_id 锁残留时也拒绝（可能仍有同轮进程）。
[ ! -e "$LOCK_OLD" ] && [ ! -L "$LOCK_OLD" ] || exit 1
[ ! -e "$LOCK" ] && [ ! -L "$LOCK" ] || exit 1
(umask 077; mkdir "$LOCK") 2>/dev/null || exit 1
trap 'rmdir "$LOCK" 2>/dev/null || :' EXIT
trap 'rmdir "$LOCK" 2>/dev/null || :; exit 1' HUP INT TERM
read_record || exit 1
OLD_STATE=$R_STATE
if [ "$1" = reset ]; then
  [ "$R_STATE" != absent ] && [ "$R_BOOT" = "$BID" ] || exit 1
  [ "$R_COUNT" != 0 ] || exit 0
  NEW_COUNT=0
elif [ "$R_STATE" = absent ]; then
  NEW_COUNT=0
elif [ "$R_BOOT" = "$BID" ]; then
  exit 0
else
  case "$R_COUNT" in 0) NEW_COUNT=1 ;; 1) NEW_COUNT=2 ;; 2|3) NEW_COUNT=3 ;; esac
fi
# Never create/replace an unknown disable object. Do not rewrite hosts or
# module.prop: neither is proven to be owned by this boot-safety protocol.
if [ "$NEW_COUNT" = 3 ]; then
  [ ! -e "$MODDIR/disable" ] && [ ! -L "$MODDIR/disable" ] || exit 1
fi
stage=$(umask 077; mktemp -d "$DATA/.boot-safety.XXXXXXXX") || exit 1
[ ! -L "$stage" ] && [ "$(stat -c '%u:%a' "$stage" 2>/dev/null)" = 0:700 ] || exit 1
(umask 077; set -C; printf '%s %s\n' "$BID" "$NEW_COUNT" > "$stage/record") || exit 1
read_record || exit 1
[ "$R_STATE" = "$OLD_STATE" ] || exit 1
mv -fT "$stage/record" "$RECORD" || exit 1
rmdir "$stage" || exit 1
if [ "$NEW_COUNT" = 3 ]; then
  # O_EXCL through noclobber: no truncation or replacement of an existing path.
  (umask 077; set -C; : > "$MODDIR/disable") 2>/dev/null || exit 1
elif [ "$#" = 0 ]; then
  # New boot only (status and same-boot invocation already returned above).
  # The helper refuses if the manager has already mounted or if locks are busy.
  # No rebuild, network, mount, or blocking lock waits in this stage.
  if [ -f "$MODDIR/scripts/adblock.sh" ]; then
    sh "$MODDIR/scripts/adblock.sh" boot-hosts || echo 'hosts: boot preparation not confirmed' >&2
  fi
fi
exit 0
