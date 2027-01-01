#!/system/bin/sh
# 卸载后、框架可用时的系统状态恢复。
# KernelSU / FinaSU / Magisk 都在开机 post-fs-data 阶段执行 uninstall.sh，
# 随即删除模块目录；此时 pm / settings / cmd appops 还不可用。
# 所以 uninstall.sh 做当场能做的（停后台、解锁路径/缓存、卸自有 hosts），
# 把需要框架的项写入 $DATA/uninstall.plan，并把脚本副本留在
# $DATA/uninstall-mod；再在 /data/adb/service.d 放一个入口，框架可用后回调。
# 恢复完成后删除计划、脚本副本和入口；失败保留未完成项。
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
RESTORE=${ADB_RESTORE:-$DATA/uninstall-mod}
PLAN=$DATA/uninstall.plan
LOG=$DATA/uninstall.log
ENTRY=${ADB_SERVICE_D:-/data/adb/service.d}/ksu_adblock_uninstall.sh

log() { echo "$*" >> "$LOG" 2>/dev/null || :; }

# 入口目录的其他模块可能共用；只删除本模块写的那一个文件。
remove_entry() {
  if [ -f "$ENTRY" ] && [ ! -L "$ENTRY" ] &&
     grep -qxF "# ksu_adblock-uninstall-restore" "$ENTRY" 2>/dev/null; then
    rm -f "$ENTRY" 2>/dev/null || :
  fi
}

[ -d "$DATA" ] && [ ! -L "$DATA" ] || exit 0
if [ ! -f "$PLAN" ] || [ -L "$PLAN" ]; then remove_entry; exit 0; fi
[ -d "$RESTORE/scripts" ] && [ ! -L "$RESTORE" ] || { log '卸载恢复脚本副本缺失；保留计划待人工处理。'; exit 1; }
# 开机入口由 service.d 启动；service.d 执行时可能还没到 boot_completed，先在后台等到框架就绪。
if [ "${ADB_UNINSTALL_BOOT_WAIT:-0}" = 1 ]; then
  _bw=0
  while [ "$(getprop sys.boot_completed 2>/dev/null)" != 1 ] && [ "$_bw" -lt 600 ]; do
    sleep 1
    _bw=$((_bw + 1))
  done
fi
[ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || exit 0
# 同一时刻只允许一个恢复实例。
mkdir "$DATA/restore.lock" 2>/dev/null || exit 0
trap 'rmdir "$DATA/restore.lock" 2>/dev/null' EXIT
trap 'exit 1' HUP INT TERM

_next=$PLAN.next.$$
: > "$_next" || exit 1

while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  _ok=0
  case "$entry" in
    system-restore) sh "$RESTORE/scripts/system.sh" uninstall-restore >> "$LOG" 2>&1 && _ok=1 ;;
    firewall-managed) sh "$RESTORE/scripts/firewall_managed.sh" remove >> "$LOG" 2>&1 && _ok=1 ;;
    firewall-legacy)  sh "$RESTORE/scripts/firewall.sh" uninstall-restore >> "$LOG" 2>&1 && _ok=1 ;;
    skipapk)  sh "$RESTORE/scripts/skipapk.sh" remove >> "$LOG" 2>&1 && _ok=1 ;;
    observe)  sh "$RESTORE/scripts/observe.sh" stop >> "$LOG" 2>&1 && _ok=1 ;;
    *) continue ;;
  esac
  if [ "$_ok" = 1 ]; then
    log "恢复完成: $entry"
  else
    printf '%s\n' "$entry" >> "$_next"
    log "恢复失败，保留: $entry"
  fi
done < "$PLAN"

if [ -s "$_next" ]; then
  mv -f "$_next" "$PLAN" 2>/dev/null || rm -f "$_next"
  log '卸载恢复未全部完成；保留未完成项下次再试。'
else
  rm -f "$_next" "$PLAN" 2>/dev/null
  rm -rf "$RESTORE" 2>/dev/null
  remove_entry
  log '卸载恢复全部完成。'
  # 自动开机恢复完成且没有遗留项时清理模块数据目录；手动调用不带该标记，保留现场便于核查。
  if [ "${ADB_UNINSTALL_BOOT_WAIT:-0}" = 1 ] && [ "${ADB_UNINSTALL_PURGE:-0}" = 1 ]; then
    cd / 2>/dev/null || :
    rm -rf -- "$DATA" 2>/dev/null || :
  fi
fi
exit 0
