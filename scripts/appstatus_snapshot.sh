#!/system/bin/sh
# Display-only snapshot. read never refreshes; never use for authorization.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DIR=$DATA/.display-app-status-v1
FILE=$DIR/snapshot
OWNER=$DIR/owner
umask 077
fail() { echo 'appstatus_snapshot=unknown'; exit 1; }
private_dir() { [ ! -L "$1" ] && [ -d "$1" ] && [ "$(stat -c '%u:%a' "$1" 2>/dev/null)" = 0:700 ]; }
private_file() { [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c '%u:%a:%h' "$1" 2>/dev/null)" = 0:600:1 ]; }
valid_owner() {
  private_file "$OWNER" && [ "$(stat -c '%s' "$OWNER" 2>/dev/null)" = 31 ] &&
    [ "$(cat "$OWNER" 2>/dev/null)" = netclean-display-app-status-v1 ]
}
trusted_data() {
  [ ! -L "$DATA" ] && [ -d "$DATA" ] && [ "$(stat -c '%u' "$DATA" 2>/dev/null)" = 0 ] || return 1
  case $(stat -c '%a' "$DATA" 2>/dev/null) in 7[0145][0145]) return 0;; *) return 1;; esac
}
boot_id() {
  _b=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
  case $_b in ''|*[!a-fA-F0-9-]*) return 1;; esac
  [ "${#_b}" -le 64 ] && printf '%s' "$_b"
}
valid() {
  private_file "$1" || return 1
  _size=$(stat -c '%s' "$1" 2>/dev/null) || return 1
  case $_size in ''|*[!0-9]*|?????*) return 1;; esac
  [ "$_size" -le 4096 ] || return 1
  [ "$(tail -c 1 "$1" 2>/dev/null | od -An -tu1 | tr -d ' \n')" = 10 ] || return 1
  LC_ALL=C awk -F= '
    NR==1 {if($0!="appstatus_snapshot=v1")exit 1;next}
    NR==2 {if($1!="time"||NF!=2||$2!~/^[0-9]+$/||length($2)>12)exit 1;next}
    NR==3 {if($1!="boot"||NF!=2||$2!~/^[a-fA-F0-9-]+$/||length($2)>64)exit 1;next}
    NR==4 {if($1!="learn_auto"||$2!~/^(0|1|unknown)$/||NF!=2)exit 1;next}
    NR==5 {if($1!="splash_enabled"||$2!~/^(0|1|unknown)$/||NF!=2)exit 1;next}
    NR==6 {if($1!="splash_legacy"||$2!~/^(0|1|unknown)$/||NF!=2)exit 1;next}
    NR==7 {if($1!="splash_registered"||NF!=2||($2!="unknown"&&($2!~/^[0-9]+$/||length($2)>8)))exit 1;next}
    NR==8 {if($1!="splash_skipped"||NF!=2||($2!="unknown"&&($2!~/^[0-9]+$/||length($2)>8)))exit 1;next}
    NR==9 {if($1!="skip_state"||$2!~/^(on|off|unknown)$/||NF!=2)exit 1;next}
    NR==10 {if($1!="skip_mode"||$2!~/^(independent|legacy|unknown)$/||NF!=2)exit 1;next}
    NR==11 {if($0!="splash_chattr=unknown")exit 1;next}
    NR==12 {if($0!="other=unknown")exit 1;next}
    NR==13 {if($0!="end=1")exit 1;next}
    {exit 1} END {if(NR!=13)exit 1}
  ' "$1"
}
# Marker state requires an accessible parent and regular nonsymlink file.
marker() {
  if [ ! -d "$DATA" ] || [ ! -r "$DATA" ] || [ ! -x "$DATA" ] || [ -L "$1" ]; then echo unknown
  elif [ -f "$1" ]; then echo 1
  elif [ -e "$1" ]; then echo unknown
  else echo 0; fi
}
count_lines() {
  if [ -L "$1" ]; then echo unknown; return; fi
  if [ ! -e "$1" ]; then echo 0; return; fi
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then echo unknown; return; fi
  _size=$(stat -c '%s' "$1" 2>/dev/null) || { echo unknown; return; }
  case $_size in ''|*[!0-9]*|????????*) echo unknown; return;; esac
  [ "$_size" -le 1048576 ] || { echo unknown; return; }
  _n=$(LC_ALL=C awk 'length($0) {n++} END {print n+0}' "$1" 2>/dev/null) || { echo unknown; return; }
  case $_n in ''|*[!0-9]*|?????????*) echo unknown;; *) echo "$_n";; esac
}
trusted_data || fail
case "$1" in
  read)
    private_dir "$DIR" && valid_owner && valid "$FILE" || fail
    now=$(date +%s 2>/dev/null) || fail
    case $now in ''|*[!0-9]*|?????????????*) fail;; esac
    saved=$(awk -F= 'NR==2 {print $2}' "$FILE") || fail
    oldboot=$(awk -F= 'NR==3 {print $2}' "$FILE") || fail
    current=$(boot_id) || fail
    [ "$current" = "$oldboot" ] && [ "$now" -ge "$saved" ] && [ $((now-saved)) -le 2100 ] || fail
    # guard 可按省电档每 600 秒甚至 1800 秒运行一次。旧摘要仅作
    # 有时间戳的过期参考，绝不用于启用开关或替代实时回读。
    if [ $((now-saved)) -le 300 ]; then echo freshness=fresh; else echo freshness=stale; fi
    cat "$FILE" || fail ;;
  refresh)
    if [ ! -e "$DIR" ] && [ ! -L "$DIR" ]; then
      mkdir -m 700 "$DIR" 2>/dev/null || fail
      (set -C; printf '%s\n' netclean-display-app-status-v1 > "$OWNER") 2>/dev/null || fail
    fi
    private_dir "$DIR" && valid_owner || fail
    mkdir -m 700 "$DIR/lock" 2>/dev/null || fail
    made=0
    cleanup() { [ "$made" = 1 ] && rm -f "$DIR/lock/output"; rmdir "$DIR/lock" 2>/dev/null; }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    if [ -e "$FILE" ] || [ -L "$FILE" ]; then valid "$FILE" || fail; fi
    now=$(date +%s 2>/dev/null) || fail
    case $now in ''|*[!0-9]*|?????????????*) fail;; esac
    boot=$(boot_id) || fail
    learn=$(marker "$DATA/auto_learn_on")
    enabled=$(marker "$DATA/splash.enable")
    locked=$(count_lines "$DATA/splash_locked.list")
    skipped=$(count_lines "$DATA/splash_skip.txt")
    legacy=0
    if [ "$enabled" = 0 ]; then
      case $locked in unknown) enabled=unknown; legacy=unknown;; 0) :;; *) enabled=1; legacy=1;; esac
    elif [ "$enabled" = unknown ]; then legacy=unknown; fi
    state=unknown; mode=unknown
    if command -v timeout >/dev/null 2>&1; then
      result=$(timeout 10 sh "$MODDIR/scripts/skip_control.sh" status 2>/dev/null) || result=
      parsed=$(printf '%s\n' "$result" | LC_ALL=C awk -F= '
        $1=="state" && NF==2 && $2~/^(on|off|unknown)$/ {s=$2; ns++;next}
        $1=="mode" && NF==2 && $2~/^(independent|legacy)$/ {m=$2; nm++;next}
        $1=="reason" && NF==2 && $2~/^[a-z-]+$/ {nr++;next}
        ($1=="independent_marker"||$1=="gesture_off"||$1=="apk_off") && NF==2 && $2~/^(present|absent|invalid)$/ {if(seen[$1]++)exit 1; n++;next}
        {exit 1} END {if(NR!=6||ns!=1||nm!=1||nr!=1||n!=3)exit 1;print s " " m}
      ') || parsed=
      if [ -n "$parsed" ]; then state=${parsed%% *}; mode=${parsed#* }; fi
    fi
    tmp=$DIR/lock/output
    (set -C; : > "$tmp") 2>/dev/null || fail
    made=1
    printf 'appstatus_snapshot=v1\ntime=%s\nboot=%s\nlearn_auto=%s\nsplash_enabled=%s\nsplash_legacy=%s\nsplash_registered=%s\nsplash_skipped=%s\nskip_state=%s\nskip_mode=%s\nsplash_chattr=unknown\nother=unknown\nend=1\n' "$now" "$boot" "$learn" "$enabled" "$legacy" "$locked" "$skipped" "$state" "$mode" > "$tmp" || fail
    valid "$tmp" || fail
    mv -fT "$tmp" "$FILE" || fail
    echo appstatus_snapshot=updated ;;
  *) fail ;;
esac
