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

# —— pid 记录恢复 ——
# 软重启 / 升级会清掉 pid 文件，而旧 worker 仍活着并占着上面的锁：
# 新 worker 抢不到锁就退出、也不会写 pid，状态页与自动恢复于是永远找不到它。
# 只按命令行里的脚本绝对路径找「唯一、非僵尸、非自身」的进程；父子同命令行时取最上层。
# 读取失败、多个候选或无法确认时返回失败：不猜测，也不向任何进程发信号。
daemon_pid_find() { # <脚本绝对路径> [必需参数]
  _dpf_path=$1; _dpf_need=${2:-}
  [ -n "$_dpf_path" ] || return 1
  _dpf_base=${_dpf_path##*/}
  _dpf_cands=$(grep -l -e "$_dpf_base" /proc/[0-9]*/cmdline 2>/dev/null) || _dpf_cands=
  _dpf_n=0; _dpf_one=
  for _dpf_f in $_dpf_cands; do
    _dpf_p=${_dpf_f#/proc/}; _dpf_p=${_dpf_p%/cmdline}
    case "$_dpf_p" in ''|*[!0-9]*) continue ;; esac
    [ "$_dpf_p" != "$$" ] || continue
    _dpf_line=; { IFS= read -r _dpf_line < "/proc/$_dpf_p/stat"; } 2>/dev/null || continue
    _dpf_line=${_dpf_line##*) }; set -f; set -- $_dpf_line; set +f
    case "${1:-}" in Z|X|'') continue ;; esac
    _dpf_ppid=${2:-}
    case "$_dpf_ppid" in ''|*[!0-9]*) _dpf_ppid=0 ;; esac
    _dpf_args=$(tr '\000' '\n' < "$_dpf_f" 2>/dev/null) || continue
    printf '%s\n' "$_dpf_args" | grep -qxF -e "$_dpf_path" || continue
    if [ -n "$_dpf_need" ]; then
      printf '%s\n' "$_dpf_args" | grep -qxF -e "$_dpf_need" || continue
    fi
    # 命令行相同的子进程（如事件管道的子 shell）不算另一个守护。
    _dpf_child=0
    for _dpf_g in $_dpf_cands; do
      _dpf_q=${_dpf_g#/proc/}; _dpf_q=${_dpf_q%/cmdline}
      [ "$_dpf_q" = "$_dpf_ppid" ] && { _dpf_child=1; break; }
    done
    [ "$_dpf_child" = 0 ] || continue
    _dpf_n=$((_dpf_n + 1)); _dpf_one=$_dpf_p
  done
  [ "$_dpf_n" = 1 ] || return 1
  printf '%s\n' "$_dpf_one"
}
daemon_pid_write() { # <pid 文件绝对路径> <pid>
  _dpw_f=$1; _dpw_p=$2
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || return 1
  case "$_dpw_f" in "$DATA"/*) [ "${_dpw_f%/*}" = "$DATA" ] || return 1 ;; *) return 1 ;; esac
  [ ! -L "$_dpw_f" ] || return 1
  if [ -e "$_dpw_f" ] && [ ! -f "$_dpw_f" ]; then return 1; fi
  _dpw_tmp=$DATA/.pid.$$.${_dpw_f##*/}
  if [ -L "$_dpw_tmp" ] || { [ -e "$_dpw_tmp" ] && [ ! -f "$_dpw_tmp" ]; }; then return 1; fi
  (umask 077; printf '%s\n' "$_dpw_p" > "$_dpw_tmp") || return 1
  mv -f -- "$_dpw_tmp" "$_dpw_f" || { rm -f -- "$_dpw_tmp"; return 1; }
}
