#!/system/bin/sh
# Non-authoritative, display-only package summary. Never use to authorize writes.
# No labels or selection state are persisted. Failure preserves the old snapshot.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
DIR=$DATA/.display-apps-v1
FILE=$DIR/snapshot
OWNER=$DIR/owner
TTL=300
umask 077
fail() { echo 'apps_snapshot=unknown'; exit 1; }
private_dir() { [ ! -L "$1" ] && [ -d "$1" ] && [ "$(stat -c '%u:%a' "$1" 2>/dev/null)" = 0:700 ]; }
private_file() { [ ! -L "$1" ] && [ -f "$1" ] && [ "$(stat -c '%u:%a:%h' "$1" 2>/dev/null)" = 0:600:1 ]; }
size_ok() {
  _size=$(stat -c '%s' "$1" 2>/dev/null) || return 1
  case $_size in ''|*[!0-9]*) return 1;; esac
  [ "${#_size}" -le 8 ] && [ "$_size" -le "$2" ]
}
trusted_data() {
  [ ! -L "$DATA" ] && [ -d "$DATA" ] || return 1
  [ "$(stat -c '%u' "$DATA" 2>/dev/null)" = 0 ] || return 1
  case $(stat -c '%a' "$DATA" 2>/dev/null) in 7[0145][0145]) return 0;; *) return 1;; esac
}
boot_id() {
  _boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
  case $_boot in ''|*[!a-fA-F0-9-]*) return 1;; esac
  [ "${#_boot}" -le 64 ] && printf '%s' "$_boot"
}
valid() {
  private_file "$1" && size_ok "$1" 2097152 || return 1
  LC_ALL=C awk -F '\t' '
    NR==1 {if ($0!="apps_snapshot=v1") exit 1; next}
    NR==2 {if ($1!="time" || NF!=2 || $2 !~ /^[0-9]+$/ || length($2)>12) exit 1; next}
    NR==3 {if ($1!="boot" || NF!=2 || $2 !~ /^[a-fA-F0-9-]+$/ || length($2)>64) exit 1; next}
    $1=="end" {if(NF!=2 || ended || $2 !~ /^[0-9]+$/ || $2+0!=NR-4) exit 1; ended=1; next}
    {if (ended || NF!=2 || ($1!="system" && $1!="user") || length($2)>255 || ($2!="android" && $2 !~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/) || seen[$2]++) exit 1; if ($1=="system") sys++}
    END {if (NR<5 || NR>10004 || !sys || !ended) exit 1}
  ' "$1"
}
trusted_data || fail
case "$1" in
  read)
    private_dir "$DIR" && private_file "$OWNER" && size_ok "$OWNER" 64 &&
      [ "$(cat "$OWNER" 2>/dev/null)" = 'netclean-display-apps-v1' ] && valid "$FILE" || fail
    now=$(date +%s 2>/dev/null) || fail
    case $now in ''|*[!0-9]*) fail;; esac
    saved=$(awk -F '\t' 'NR==2 {print $2}' "$FILE")
    oldboot=$(awk -F '\t' 'NR==3 {print $2}' "$FILE")
    current=$(boot_id) || fail
    [ "$current" = "$oldboot" ] && [ "$now" -ge "$saved" ] && [ $((now-saved)) -le "$TTL" ] || fail
    echo 'freshness=fresh'
    cat "$FILE" || fail
    ;;
  refresh)
    command -v timeout >/dev/null 2>&1 || fail
    if [ ! -e "$DIR" ] && [ ! -L "$DIR" ]; then
      mkdir -m 700 "$DIR" 2>/dev/null || fail
      (set -C; printf '%s\n' 'netclean-display-apps-v1' > "$OWNER") 2>/dev/null || fail
    fi
    private_dir "$DIR" && private_file "$OWNER" && size_ok "$OWNER" 64 &&
      [ "$(cat "$OWNER" 2>/dev/null)" = 'netclean-display-apps-v1' ] || fail
    # Never remove or take over an existing lock, even if it appears abandoned.
    mkdir -m 700 "$DIR/lock" 2>/dev/null || fail
    made_system=0; made_user=0; made_output=0
    cleanup() {
      [ "$made_system" = 1 ] && rm -f "$DIR/lock/system"
      [ "$made_user" = 1 ] && rm -f "$DIR/lock/user"
      [ "$made_output" = 1 ] && rm -f "$DIR/lock/output"
      rmdir "$DIR/lock" 2>/dev/null
    }
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    if [ -e "$FILE" ] || [ -L "$FILE" ]; then valid "$FILE" || fail; fi
    now=$(date +%s 2>/dev/null) || fail
    case $now in ''|*[!0-9]*) fail;; esac
    boot=$(boot_id) || fail
    # Limit output and execution time; failure, truncation or invalid lines abort.
    for kind in system user; do
      case $kind in system) flag=-s;; user) flag=-3;; esac
      tmp=$DIR/lock/$kind
      (set -C; : > "$tmp") 2>/dev/null || fail
      case $kind in system) made_system=1;; user) made_user=1;; esac
      (ulimit -f 2048 || exit 1; timeout 15 pm list packages "$flag" > "$tmp" 2>/dev/null) || fail
      size_ok "$tmp" 1048576 || fail
    done
    tmp=$DIR/lock/output
    (set -C; : > "$tmp") 2>/dev/null || fail
    made_output=1
    (
      printf 'apps_snapshot=v1\ntime\t%s\nboot\t%s\n' "$now" "$boot"
      LC_ALL=C awk '
        {if (substr($0,1,8)!="package:") exit 1; print kind "\t" substr($0,9)}
      ' kind=system "$DIR/lock/system" || exit 1
      LC_ALL=C awk '
        {if (substr($0,1,8)!="package:") exit 1; print kind "\t" substr($0,9)}
      ' kind=user "$DIR/lock/user" || exit 1
    ) > "$tmp" || fail
    count=$(awk 'END {print NR-3}' "$tmp") || fail
    case "$count" in ''|*[!0-9]*) fail;; esac
    printf 'end\t%s\n' "$count" >> "$tmp" || fail
    valid "$tmp" || fail
    mv -fT "$tmp" "$FILE" || fail
    echo 'apps_snapshot=updated'
    ;;
  *) fail;;
esac
