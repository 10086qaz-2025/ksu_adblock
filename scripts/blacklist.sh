#!/system/bin/sh
# All blacklist mutations share the rebuild lock. Never reclaim an unknown lock.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
BL=$DATA/blacklist.txt
LOCK=$DATA/build.lock
held=0
tmp= base= last=
cleanup() {
  [ -z "$tmp" ] || rm -f "$tmp"
  [ -z "$base" ] || rm -f "$base"
  [ -z "$last" ] || rm -f "$last"
  if [ "$held" = 1 ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ]; then
    rm -f "$LOCK/pid" && rmdir "$LOCK" 2>/dev/null
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
i=0
while ! mkdir "$LOCK" 2>/dev/null; do
  i=$((i+1)); [ "$i" -ge 120 ] && { echo 'build-lock-timeout'; exit 1; }
  sleep 0.5 2>/dev/null || sleep 1
done
echo $$ > "$LOCK/pid" || { rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null; exit 1; }
held=1
[ -f "$BL" ] && [ ! -L "$BL" ] || { echo 'blacklist unavailable'; exit 1; }
umask 077
case "$1" in
  read)
    # A length plus end marker detects a truncated bridge response.
    n=$(wc -c < "$BL") || exit 1
    printf 'BYTES:%s\n' "$n"
    tmp=$(mktemp "$DATA/.blacklist-read.XXXXXXXXXX") || exit 1
    base64 "$BL" > "$tmp" || exit 1
    tr -d '\n\r' < "$tmp" || exit 1
    printf '\nBLACKLIST-END\n'
    ;;
  save)
    [ "$#" = 3 ] || exit 1
    base=$(mktemp "$DATA/.blacklist-base.XXXXXXXXXX") || exit 1
    tmp=$(mktemp "$DATA/.blacklist-new.XXXXXXXXXX") || exit 1
    printf '%s' "$2" | base64 -d > "$base" || exit 1
    cmp -s "$base" "$BL" || { echo 'blacklist-conflict'; exit 2; }
    printf '%s' "$3" | base64 -d > "$tmp" || exit 1
    mv -fT "$tmp" "$BL" || exit 1
    ;;
  append)
    [ "$#" = 2 ] || exit 1
    case "$2" in ''|*[!a-z0-9.-]*) exit 1;; esac
    # Match only active domain lines, not comments or substrings.
    awk -v d="$2" '{s=$0; sub(/\r$/, "", s); if (s == d) found=1} END {exit !found}' "$BL"; _rc=$?
    if [ "$_rc" = 0 ]; then
      echo 'blacklist-exists'; exit 0
    fi
    [ "$_rc" = 1 ] || exit 1
    tmp=$(mktemp "$DATA/.blacklist-new.XXXXXXXXXX") || exit 1
    cat "$BL" > "$tmp" || exit 1
    if [ -s "$BL" ]; then
      last=$(mktemp "$DATA/.blacklist-last.XXXXXXXXXX") || exit 1
      tail -c 1 "$BL" > "$last" || exit 1
      [ "$(wc -l < "$last")" -ne 0 ] || printf '\n' >> "$tmp" || exit 1
    fi
    printf '%s\n' "$2" >> "$tmp" || exit 1
    mv -fT "$tmp" "$BL" || exit 1
    ;;
  *) exit 1;;
esac
