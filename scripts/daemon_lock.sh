# Shared lifetime lock for module daemons. Never unlink a lock file: a
# second opener could otherwise acquire a different inode for the same role.
daemon_claim() {
  case "$1" in guard|fgwatch|learn|stats|firewall|firewall_intent|firewall_watch) ;; *) return 1 ;; esac
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || return 1
  _daemon_lock=$DATA/.daemon-$1.lock
  if [ ! -e "$_daemon_lock" ] && [ ! -L "$_daemon_lock" ]; then
    (umask 077; set -C; : > "$_daemon_lock") 2>/dev/null || :
  fi
  [ -f "$_daemon_lock" ] && [ ! -L "$_daemon_lock" ] &&
    [ "$(stat -c '%u:%h' "$_daemon_lock" 2>/dev/null)" = "$(id -u):1" ] || return 1
  # FD 9 lives for the duration of the worker, not just its launcher.
  exec 9< "$_daemon_lock" || return 1
  # mksh marks shell-opened FDs above 2 close-on-exec. Duplicate the same
  # open file description to stdin for the external flock command.
  if command -v flock >/dev/null 2>&1; then
    flock -n 0 <&9 || { exec 9<&-; return 1; }
  else
    for _daemon_bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
      [ -x "$_daemon_bb" ] && "$_daemon_bb" --list 2>/dev/null | grep -qx flock && break
    done
    [ -x "$_daemon_bb" ] && "$_daemon_bb" --list 2>/dev/null | grep -qx flock &&
      "$_daemon_bb" flock -n 0 <&9 || { exec 9<&-; return 1; }
  fi
  return 0
}
