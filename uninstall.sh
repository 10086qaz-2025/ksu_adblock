#!/system/bin/sh
# 卸载恢复：管理器在开机 post-fs-data 阶段运行 uninstall.sh，随后删除模块目录；
# 此时 pm / settings / cmd appops 尚不可用。所以这里只做当场能做的：
# 停守护与一次性任务、解锁路径/缓存、卸载自有 hosts。
# 依赖框架的项写入 $DATA/uninstall.plan，脚本副本留在 $DATA/uninstall-mod，
# 并在 /data/adb/service.d 放入口，开机后由 uninstall_restore.sh 继续恢复。
# 不猜测归属；失败保留数据与记录，下次开机继续。
MODDIR=${0%/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
LOG=$DATA/uninstall.log
RESTORE=$DATA/uninstall-mod
PLAN=$DATA/uninstall.plan
SERVICE_D=${ADB_SERVICE_D:-/data/adb/service.d}
ENTRY=$SERVICE_D/ksu_adblock_uninstall.sh

[ ! -L "$DATA" ] && mkdir -p "$DATA" 2>/dev/null || { echo '卸载数据目录不可信，未执行恢复' >&2; exit 1; }
if [ ! -e "$LOG" ] && [ ! -L "$LOG" ]; then (umask 077; set -C; : > "$LOG") 2>/dev/null || :; fi
if [ -L "$LOG" ] || [ ! -f "$LOG" ] || [ "$(stat -c '%u:%h' "$LOG" 2>/dev/null)" != "$(id -u):1" ]; then
  echo '卸载日志位置不可确认，保留原文件；输出仅显示在卸载界面' >&2
  LOG=/dev/null
fi
log() { echo "$*"; echo "$*" >> "$LOG" 2>/dev/null || echo '无法写入卸载日志' >&2; }
failed=0
plan=' '
mark_after_boot() { # 登记需要框架后才能执行的恢复项（去重）
  case "$plan" in *" $1 "*) return 0 ;; esac
  plan="$plan$1 "
}

log '卸载恢复开始；本地记录保存在此目录。'
if [ ! -d "$MODDIR/scripts" ]; then
  log '模块脚本目录不可用；保留数据待人工处理。'
  exit 1
fi
rm -rf "$RESTORE" 2>/dev/null
mkdir -p "$RESTORE" 2>/dev/null && cp -a "$MODDIR/scripts" "$RESTORE/scripts" 2>/dev/null || {
  log '恢复脚本副本创建失败；保留数据待人工处理。'
  exit 1
}
S=$RESTORE/scripts

run_now() {
  _name=$1
  if [ ! -f "$S/$2" ]; then log "$_name 恢复脚本缺失；保留数据。"; failed=1; return 1; fi
  if sh "$S/$2" "$3" >> "$LOG" 2>&1; then log "$_name 恢复命令完成。"; return 0; fi
  log "$_name 恢复失败；保留数据。"
  failed=1
  return 1
}

# 先停后台，防止卸载过程中重新加锁或重装组件。
(umask 077; set -C; : > "$DATA/uninstall.in-progress") 2>/dev/null || :
if [ -f "$S/guard.sh" ]; then sh "$S/guard.sh" stop >> "$LOG" 2>&1 || { log 'guard 停止失败。'; failed=1; }; fi
rm -f "$DATA/pathlock.enable" "$DATA/splash.enable" "$DATA/observe.enable" "$DATA/firewall.enable" 2>/dev/null || {
  log '停止守护标记失败。'; failed=1; }
[ -f "$S/adblock.sh" ] && sh "$S/adblock.sh" stop-tasks >> "$LOG" 2>&1 || :

# 当场可做：自有 hosts 挂载、路径锁、开屏缓存锁。
if [ -f "$S/adblock.sh" ]; then run_now hosts adblock.sh uninstall-unmount || :; fi
if [ -f "$S/splash.sh" ] && { [ -e "$DATA/splash_locked.list" ] || [ -e "$DATA/splash.enable" ]; }; then
  run_now splash splash.sh unlockall || :
  [ -s "$DATA/splash_locked.list" ] && { log 'splash 仍有锁定记录；保留数据待人工核查。'; failed=1; }
fi
if [ -f "$S/pathlock.sh" ] && { [ -e "$DATA/pathlock_done.txt" ] || [ -e "$DATA/pathlock.pending" ]; }; then
  run_now pathlock pathlock.sh unlock || :
  [ -s "$DATA/pathlock_done.txt" ] && { log 'pathlock 仍有恢复记录；保留数据待人工核查。'; failed=1; }
  [ -e "$DATA/pathlock.pending" ] && { log 'pathlock.pending 待人工核查，未自动解锁。'; failed=1; }
fi

# 其他 pending 也不能因卸载而遗失。
for pending in "$DATA"/*.pending; do
  [ -e "$pending" ] || [ -L "$pending" ] || continue
  if [ "$pending" = "$DATA/rebuild.pending" ] && [ ! -L "$pending" ] && [ -f "$pending" ] &&
     [ "$(stat -c %s "$pending" 2>/dev/null)" -le 32 ] 2>/dev/null &&
     awk 'NR==1 && ($0=="missing" || $0~/^[0-9]+$/) && length($0)<=10 {ok=1} END{exit !(NR==1&&ok)}' "$pending" 2>/dev/null; then
    continue
  fi
  log "待处理记录: $pending"
  failed=1
done

# 需要框架的项：先登记，开机后再做。
if [ -s "$DATA/system_applied.txt" ]; then
  grep -qE '^(miui:|pm:|analytics:|xsof:)' "$DATA/system_applied.txt" && mark_after_boot system-restore
fi
if [ -e "$DATA/firewall.managed.state" ] || [ -e "$DATA/firewall.managed.token" ]; then
  mark_after_boot firewall-managed
fi
if [ -d "$DATA/firewall_bak" ] || [ -e "$DATA/firewall.enable" ] || [ -e "$DATA/firewall.conf" ]; then
  mark_after_boot firewall-legacy
fi
if [ -e "$DATA/skipapk.ver" ] || [ -e "$DATA/skip_rules.txt" ] || [ -e "$DATA/skip_independent" ] ||
   [ -d "$DATA/ruleset" ]; then
  mark_after_boot skipapk
fi
if [ -e "$DATA/observe.enable" ] || [ -e "$DATA/observe.pid" ]; then
  mark_after_boot observe
fi
if [ -e "$DATA/skipapk.pid" ] || [ -e "$DATA/appwatch.pid" ]; then
  rm -f "$DATA/skipapk.pid" "$DATA/appwatch.pid" 2>/dev/null || failed=1
fi

if [ "$plan" != " " ]; then
  printf '%s\n' "$plan" | tr ' ' '\n' | sed '/^$/d' > "$PLAN" 2>/dev/null || { log '无法写入恢复计划；保留数据。'; failed=1; }
  if [ -d "$SERVICE_D" ] && [ ! -L "$SERVICE_D" ]; then
    # 先写临时文件、补可执行权限再改名：KSU/Magisk/FinaSU 只执行带 x 的脚本。
    # service.d 阶段可能还没到 boot_completed，入口用 spawn.sh 在后台等待 boot_completed
    # 后再执行恢复；全部完成后清理数据目录。
    (umask 077; set -C; printf '%s\n' \
      '# ksu_adblock-uninstall-restore' \
      "sh '$RESTORE/scripts/spawn.sh' /dev/null sh -c 'ADB_UNINSTALL_BOOT_WAIT=1 ADB_UNINSTALL_PURGE=1 sh \"\$1/scripts/uninstall_restore.sh\"' _ '$RESTORE'" > "$ENTRY.new") 2>/dev/null &&
      chmod 0755 "$ENTRY.new" 2>/dev/null &&
      mv -f "$ENTRY.new" "$ENTRY" 2>/dev/null || {
      rm -f "$ENTRY.new" 2>/dev/null; log '无法创建开机恢复入口；保留数据。'; failed=1; }
    [ -f "$ENTRY" ] || :
  else
    log 'service.d 不可用；无法安排开机后恢复。'
    failed=1
  fi
  log "待开机后恢复:$(printf '%s' "$plan" | sed 's/ /, /g;s/, *$//')"
fi

rm -f "$DATA/uninstall.in-progress" 2>/dev/null
if [ "$failed" = 1 ]; then
  log "恢复未完成；完整数据目录保留: $DATA"
  exit 1
fi
if [ "$plan" = " " ]; then
  log '当场恢复完成；没有需要开机后继续的项'
else
  log "当场恢复完成；依赖框架的项开机后继续:$(printf '%s' "$plan" | sed 's/^ *//;s/ *$//;s/ /, /g')"
fi
exit 0
