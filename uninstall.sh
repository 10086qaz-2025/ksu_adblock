#!/system/bin/sh
# 卸载时仅通过负责登记的组件恢复；不猜测文件所有权或原权限。
MODDIR=${0%/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
LOG=$DATA/uninstall.log

[ ! -L "$DATA" ] && mkdir -p "$DATA" 2>/dev/null || { echo '卸载数据目录不可信，未执行恢复' >&2; exit 1; }
if [ ! -e "$LOG" ] && [ ! -L "$LOG" ]; then
  (umask 077; set -C; : > "$LOG") 2>/dev/null || :
fi
if [ -L "$LOG" ] || [ ! -f "$LOG" ] || [ "$(stat -c '%u:%h' "$LOG" 2>/dev/null)" != "$(id -u):1" ]; then
  echo '卸载日志位置不可确认，保留原文件；输出仅显示在卸载界面' >&2
  LOG=/dev/null
fi
log() { echo "$*"; echo "$*" >> "$LOG" 2>/dev/null || echo '无法写入卸载日志' >&2; }
failed=0
firewall_was_enabled=0
if [ -e "$DATA/firewall.enable" ] || [ -L "$DATA/firewall.enable" ]; then firewall_was_enabled=1; fi
splash_was_enabled=0
[ -e "$DATA/splash.enable" ] && splash_was_enabled=1
log '卸载恢复开始；本地记录保存在此目录。'
# 先停止周期任务，避免恢复后重新加锁。
if ! rm -f "$DATA/pathlock.enable" "$DATA/splash.enable" "$DATA/observe.enable"; then
  log '停止守护标记失败；保留数据，请人工检查。'
  failed=1
fi
run_restore() {
  component=$1; script=$2; action=$3
  if [ ! -f "$script" ]; then
    log "$component 恢复脚本缺失；无法确认恢复。"
    failed=1
  elif sh "$script" "$action" >> "$LOG" 2>&1; then
    log "$component 恢复命令完成。"
  else
    log "$component 恢复失败；保留数据和恢复记录。"
    failed=1
  fi
}
if [ -e "$DATA/firewall.managed.state" ] || [ -L "$DATA/firewall.managed.state" ] ||
   [ -e "$DATA/firewall.managed.token" ] || [ -L "$DATA/firewall.managed.token" ]; then
  run_restore '新版防火墙' "$MODDIR/scripts/firewall_managed.sh" remove
fi
if [ "$firewall_was_enabled" = 1 ] || [ -d "$DATA/firewall_bak" ]; then
  run_restore firewall "$MODDIR/scripts/firewall.sh" clear
  # The legacy marker is recovery evidence, not a verified running rule.
  if [ "$firewall_was_enabled" = 1 ]; then log '防火墙旧标记已保留，不能据此推断旧规则已恢复'; fi
else
  log 'firewall 没有启用或备份记录，跳过恢复。'
fi
run_restore pathlock "$MODDIR/scripts/pathlock.sh" unlock

if [ "$splash_was_enabled" = 1 ] || [ -s "$DATA/splash_locked.list" ]; then
  # 新版接口只处理登记路径，失败会保留记录；调用后仍须检查残留。
  run_restore splash "$MODDIR/scripts/splash.sh" unlockall
  if [ -s "$DATA/splash_locked.list" ]; then
    log 'splash 仍有锁定记录；保留数据供人工核查。'
    failed=1
  fi
fi
if [ -e "$DATA/pathlock.pending" ]; then
  log 'pathlock.pending 待人工核查，未自动解锁。'
  failed=1
fi
if [ -s "$DATA/pathlock_done.txt" ]; then
  log 'pathlock 仍有恢复记录，请人工核查。'
  failed=1
fi
# 其他 pending 也不能因卸载而遗失。
for pending in "$DATA"/*.pending; do
  [ -e "$pending" ] || [ -L "$pending" ] || continue
  if [ "$pending" = "$DATA/rebuild.pending" ] && [ ! -L "$pending" ] && [ -f "$pending" ] &&
     [ "$(stat -c %s "$pending" 2>/dev/null)" -le 32 ] 2>/dev/null &&
     awk 'NR==1 && ($0=="missing" || $0~/^[0-9]+$/) && length($0)<=10 {ok=1} END{exit !(NR==1&&ok)}' "$pending" 2>/dev/null; then
    log '历史重建请求保留；它不是未完成的卸载恢复事务。'
    continue
  fi
  log "待处理记录: $pending"
  failed=1
done
if [ -f "$MODDIR/scripts/observe.sh" ]; then
  run_restore observe "$MODDIR/scripts/observe.sh" stop
fi
# 包名和版本记录不能证明组件由本次安装创建；卸载应用会删除其数据。
# 保留组件和授权，交由用户在系统设置中自行决定是否关闭或卸载。
log '开屏跳过组件及无障碍授权已保留；如不再使用，请在系统设置中自行关闭或卸载。'
log 'system 开关按设计由用户自行恢复；卸载未自动修改。'
# 数据可能还包含用户配置、回收站和无法验证的恢复记录；即使各接口
# 返回成功也不自动删除，避免不可逆丢失。由用户核查后自行处理。
if [ "$failed" = 1 ]; then
  log "恢复未完成；完整数据目录保留: $DATA"
  exit 1
fi
log "恢复命令完成；为保护用户数据，目录仍保留: $DATA"
exit 0
