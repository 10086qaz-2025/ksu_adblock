#!/system/bin/sh
# 用法：sh spawn.sh [+]日志文件 命令 参数…
# 让命令在新的会话里后台运行：WebUI / 管理器的 shell 结束后也不会被连带结束。
# 为避免截断来源不明的文件或符号链接，两种写法均追加。
# “submitted”仅表示已提交后台启动，不证明目标已执行或业务成功。
[ "$#" -ge 2 ] || { echo 'spawn: missing log or command' >&2; exit 2; }
LOGF=$1; shift
case "$LOGF" in +*) LOGF=${LOGF#+};; esac
[ -n "$LOGF" ] || { echo 'spawn: empty log path' >&2; exit 2; }
[ ! -L "$LOGF" ] || { echo 'spawn: symlink log refused' >&2; exit 1; }
# command -v 在 busybox ash 中对 sh 等内建命令返回名称而非可执行文件。
# setsid/nohup 需要外部文件，因此自行按 PATH 查找并传入解析后的路径。
CMD=
case "$1" in
  */*) [ -f "$1" ] && [ -x "$1" ] && CMD=$1 ;;
  *)
    _rest=${PATH-}:
    while [ -n "$_rest" ]; do
      _dir=${_rest%%:*}; _rest=${_rest#*:}
      [ -n "$_dir" ] || _dir=.
      if [ -f "$_dir/$1" ] && [ -x "$_dir/$1" ]; then CMD=$_dir/$1; break; fi
    done ;;
esac
[ -n "$CMD" ] || { echo 'spawn: external command not found or not executable' >&2; exit 127; }
shift
set -- "$CMD" "$@"
# 在父 shell 中打开日志，确保打开失败不会被后台异步重定向掩盖。
exec 3>>"$LOGF" || exit 1
if command -v setsid >/dev/null 2>&1; then
  setsid "$@" >&3 2>&1 </dev/null &
else
  BBX=
  for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BBX=$p && break; done
  if [ -n "$BBX" ] && $BBX --list 2>/dev/null | grep -qx setsid; then "$BBX" setsid "$@" >&3 2>&1 </dev/null &
  else nohup "$@" >&3 2>&1 </dev/null &
  fi
fi
echo submitted
