#!/system/bin/sh
# Display-only, bounded snapshot. Never use this as input to a write operation.
# A failed or interrupted refresh leaves the previous snapshot untouched.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
DIR=$DATA/.display-snapshot-v1
FILE=$DIR/snapshot
OWNER=$DIR/owner
TTL=300
umask 077

unknown() { echo 'snapshot=unknown'; exit 1; }
# Refuse links, hardlinks, non-root objects and permissive directories/files.
private_dir() {
  [ ! -L "$1" ] && [ -d "$1" ] || return 1
  [ "$(stat -c '%u:%a' "$1" 2>/dev/null)" = '0:700' ]
}
private_file() {
  [ ! -L "$1" ] && [ -f "$1" ] || return 1
  [ "$(stat -c '%u:%a:%h' "$1" 2>/dev/null)" = '0:600:1' ]
}
size_ok() {
  _sz=$(stat -c '%s' "$1" 2>/dev/null) || return 1
  case $_sz in ''|*[!0-9]*) return 1;; esac
  [ "${#_sz}" -le 10 ] || return 1
  [ "$_sz" -le "$2" ]
}
valid() {
  private_file "$1" && size_ok "$1" 4096 || return 1
  awk -F= '
    NR==1 {if ($0!="snapshot=v1") exit 1; next}
    NR==2 {if ($1!="time" || $2 !~ /^[0-9]+$/ || length($2)>12 || NF!=2) exit 1; next}
    NR==3 {if ($1!="boot" || $2 !~ /^[a-fA-F0-9-]+$/ || length($2)>64 || NF!=2) exit 1; next}
    NR>3 {if ($1 !~ /^source_(builtin|baseline|awavenue|antiad|goodbyeads|ling10007|ling10007_reward|adaway|adrules|hagezi_light|onehosts_lite|adguard_dns|stevenblack|adguard_mobile|doh|httpdns|xsof|monitor|gov|hagezi_pro|peterlowe|xiaomi|huawei|oppo|vivo|samsung|wechat_ads|splashdom)$/ || ($2!="0" && $2!="1") || NF!=2 || seen[$1]++) exit 1}
    END {if (NR<4 || NR>31 || !("source_builtin" in seen)) exit 1}
  ' "$1"
}
boot_id() {
  _boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
  case $_boot in ''|*[!a-fA-F0-9-]*) return 1;; esac
  [ "${#_boot}" -le 64 ] || return 1
  printf '%s' "$_boot"
}
# Existing installs typically create DATA with the process umask (often 0755).
# It may be searchable/readable, but must not be writable by other users. The
# actual snapshot directory and its files remain strictly private.
trusted_data() {
  [ ! -L "$1" ] && [ -d "$1" ] || return 1
  _owner=$(stat -c '%u' "$1" 2>/dev/null) || return 1
  _mode=$(stat -c '%a' "$1" 2>/dev/null) || return 1
  [ "$_owner" = 0 ] || return 1
  case $_mode in 7[0145][0145]) return 0;; *) return 1;; esac
}
trusted_data "$DATA" || unknown
case "$1" in
  read)
    private_dir "$DIR" && private_file "$OWNER" && size_ok "$OWNER" 64 &&
      [ "$(cat "$OWNER" 2>/dev/null)" = 'netclean-display-snapshot-v1' ] && valid "$FILE" || unknown
    now=$(date +%s 2>/dev/null) || unknown
    case $now in ''|*[!0-9]*) unknown;; esac
    saved=$(awk -F= 'NR==2 {print $2}' "$FILE")
    oldboot=$(awk -F= 'NR==3 {print $2}' "$FILE")
    current=$(boot_id) || current=unavailable
    freshness=stale
    if [ "$current" = "$oldboot" ] && [ "$now" -ge "$saved" ] && [ $((now-saved)) -le "$TTL" ]; then freshness=fresh; fi
    echo "freshness=$freshness"
    cat "$FILE" || unknown
    ;;
  refresh)
    if [ ! -e "$DIR" ] && [ ! -L "$DIR" ]; then
      mkdir -m 700 "$DIR" 2>/dev/null || unknown
      (set -C; printf '%s\n' 'netclean-display-snapshot-v1' > "$OWNER") 2>/dev/null || unknown
    fi
    private_dir "$DIR" || unknown
    private_file "$OWNER" && size_ok "$OWNER" 64 &&
      [ "$(cat "$OWNER" 2>/dev/null)" = 'netclean-display-snapshot-v1' ] || unknown
    # An abandoned lock intentionally disables refresh, never remove unknown objects.
    mkdir -m 700 "$DIR/lock" 2>/dev/null || unknown
    trap 'rmdir "$DIR/lock" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
    if [ -e "$FILE" ] || [ -L "$FILE" ]; then valid "$FILE" || unknown; fi
    # Do not follow input links or scan arbitrarily large inputs.
    [ ! -L "$DATA/sources.conf" ] && [ -f "$DATA/sources.conf" ] && size_ok "$DATA/sources.conf" 262144 || unknown
    now=$(date +%s 2>/dev/null) || unknown
    case $now in ''|*[!0-9]*) unknown;; esac
    boot=$(boot_id) || unknown
    sources=$(awk -F'|' '
      /^#/ || /^$/ {next}
      NF!=4 || $1 !~ /^[A-Za-z0-9_-]+$/ || ($2!="0" && $2!="1") || $3=="" || $4=="" || seen[$1]++ {bad=1; next}
      $1=="builtin" {builtin=1}
      $1 ~ /^(builtin|baseline|awavenue|antiad|goodbyeads|ling10007|ling10007_reward|adaway|adrules|hagezi_light|onehosts_lite|adguard_dns|stevenblack|adguard_mobile|doh|httpdns|xsof|monitor|gov|hagezi_pro|peterlowe|xiaomi|huawei|oppo|vivo|samsung|wechat_ads|splashdom)$/ {print "source_" $1 "=" $2}
      END {if (bad || !builtin) exit 1}
    ' "$DATA/sources.conf") || unknown
    # Temporary is exclusively created; collision means fail, never overwrite.
    tmp=$DIR/lock/output
    (set -C; : > "$tmp") 2>/dev/null || unknown
    {
      printf 'snapshot=v1\ntime=%s\nboot=%s\n' "$now" "$boot"
      printf '%s\n' "$sources"
    } > "$tmp" || unknown
    valid "$tmp" || unknown
    mv -f "$tmp" "$FILE" || unknown
    echo 'snapshot=updated'
    ;;
  *) unknown;;
esac
