#!/system/bin/sh
# 用法：sh spawn.sh [+]日志文件 命令 参数…
# 让命令在新的会话里后台运行：WebUI / 管理器的 shell 结束后也不会被连带结束。
# 日志文件前加 + 表示追加，否则先清空。
LOGF=$1; shift
case "$LOGF" in +*) LOGF=${LOGF#+};; *) : > "$LOGF";; esac
if command -v setsid >/dev/null 2>&1; then
  setsid "$@" >>"$LOGF" 2>&1 </dev/null &
else
  BBX=
  for p in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox /data/adb/*/bin/busybox; do [ -x "$p" ] && BBX=$p && break; done
  if [ -n "$BBX" ] && $BBX --list 2>/dev/null | grep -qx setsid; then $BBX setsid "$@" >>"$LOGF" 2>&1 </dev/null &
  else nohup "$@" >>"$LOGF" 2>&1 </dev/null &
  fi
fi
echo started
