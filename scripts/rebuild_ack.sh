#!/system/bin/sh
# Optional evidence only. Assumes root-owned DATA and cooperative root writers;
# it does not defend against a malicious root process replacing directories.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
ROOT=$DATA/rebuild-ack-v1
boot() {
  B=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || return 1
  printf '%s\n' "$B" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
}
private_dir() {
  [ -d "$1" ] && [ ! -L "$1" ] && [ "$(stat -c '%u:%a' "$1" 2>/dev/null)" = 0:700 ]
}
data_ok() {
  [ -d "$DATA" ] && [ ! -L "$DATA" ] || return 1
  meta=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || return 1
  case "$meta" in
    0:[0-7][0145][0145]) return 0 ;;
    *)
      case "$meta" in 0:*) chmod go-w "$DATA" 2>/dev/null || : ;; esac
      meta=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || return 1
      case "$meta" in
        0:[0-7][0145][0145]) return 0 ;;
        *) return 1 ;;
      esac ;;
  esac
}
root_ok() {
  private_dir "$ROOT" && [ -f "$ROOT/format" ] && [ ! -L "$ROOT/format" ] &&
    [ "$(stat -c '%u:%a:%h:%s' "$ROOT/format" 2>/dev/null)" = 0:600:1:15 ] &&
    [ "$(cat "$ROOT/format" 2>/dev/null)" = rebuild-ack-v1 ]
}
case "$1" in
  prepare)
    # DATA must be root-owned and not writable by group or other users.
    data_ok || exit 1
    boot || exit 1
    if (umask 077; mkdir "$ROOT") 2>/dev/null; then
      (umask 077; set -C; printf '%s\n' rebuild-ack-v1 > "$ROOT/format") 2>/dev/null || exit 1
    fi
    root_ok || exit 1
    # Bound retained evidence without deleting any unknown or old item. A busy
    # prepare lock means unknown; the rebuild itself may still proceed normally.
    prep=$ROOT/prepare.$B.lock
    (umask 077; mkdir "$prep") 2>/dev/null || exit 1
    trap 'rmdir "$prep" 2>/dev/null || :' EXIT
    total=0; current=0
    for item in "$ROOT"/job.*; do
      [ -e "$item" ] || [ -L "$item" ] || continue
      total=$((total+1))
      case "$item" in "$ROOT"/job."$B".*) current=$((current+1)) ;; esac
      [ "$total" -lt 512 ] && [ "$current" -lt 64 ] || exit 1
    done
    job=$(umask 077; mktemp -d "$ROOT/job.$B.XXXXXXXXXXXX") || exit 1
    private_dir "$job" || exit 1
    rmdir "$prep" || exit 1
    trap - EXIT
    printf '%s\n' "$job" ;;
  entered)
    job=$2; pid=$3
    data_ok && root_ok && boot || exit 1
    case "$job" in "$ROOT"/job."$B".*) token=${job#"$ROOT"/job."$B".} ;; *) exit 1 ;; esac
    case "$token" in ''|*[!A-Za-z0-9]*) exit 1 ;; esac
    [ "${#token}" = 12 ] && private_dir "$job" || exit 1
    case "$pid" in ''|*[!0-9]*|0*) exit 1 ;; esac
    IFS= read -r st < "/proc/$pid/stat" || exit 1
    case "$st" in *') '*) st=${st##*) } ;; *) exit 1 ;; esac
    # Fields after comm start at field 3; starttime is field 22.
    set -f; set -- $st; [ "$#" -ge 20 ] || exit 1
    shift 19; start=$1
    case "$start" in ''|*[!0-9]*) exit 1 ;; esac
    # Exclusive claim: pre-existing, incomplete or concurrent entries are unknown.
    (umask 077; mkdir "$job/claim") 2>/dev/null || exit 1
    (umask 077; set -C; printf 'entered-v1\n%s\n%s\n%s\n%s\n' "$B" "$token" "$pid" "$start" > "$job/claim/record") 2>/dev/null || exit 1
    # Link publication is atomic and never replaces an existing destination.
    ln -T "$job/claim/record" "$job/entered" || exit 1 ;;
  summary)
    # Counts are limited historical evidence for this boot, not proof of
    # liveness, completion, uniqueness, or even successful submission.
    data_ok && boot || { echo 'rebuild_ack=unknown'; exit 1; }
    if [ ! -e "$ROOT" ] && [ ! -L "$ROOT" ]; then echo 'rebuild_ack=none'; exit 0; fi
    root_ok || { echo 'rebuild_ack=unknown'; exit 1; }
    if [ -e "$ROOT/prepare.$B.lock" ] || [ -L "$ROOT/prepare.$B.lock" ]; then echo 'rebuild_ack=unknown'; exit 1; fi
    jobs=0; entered=0; unknown=0
    for job in "$ROOT"/job."$B".*; do
      [ -e "$job" ] || [ -L "$job" ] || continue
      jobs=$((jobs+1)); [ "$jobs" -le 64 ] || { echo 'rebuild_ack=unknown'; exit 1; }
      token=${job#"$ROOT"/job."$B".}
      case "$token" in ''|*[!A-Za-z0-9]*) echo 'rebuild_ack=unknown'; exit 1 ;; esac
      [ "${#token}" = 12 ] && private_dir "$job" || { echo 'rebuild_ack=unknown'; exit 1; }
      if [ ! -e "$job/entered" ] && [ ! -L "$job/entered" ]; then unknown=$((unknown+1)); continue; fi
      [ -f "$job/entered" ] && [ ! -L "$job/entered" ] && private_dir "$job/claim" &&
        [ -f "$job/claim/record" ] && [ ! -L "$job/claim/record" ] || { echo 'rebuild_ack=unknown'; exit 1; }
      meta=$(stat -c '%u:%a:%h:%s:%d:%i' "$job/entered" 2>/dev/null) || { echo 'rebuild_ack=unknown'; exit 1; }
      other=$(stat -c '%u:%a:%h:%s:%d:%i' "$job/claim/record" 2>/dev/null) || { echo 'rebuild_ack=unknown'; exit 1; }
      [ "$meta" = "$other" ] || { echo 'rebuild_ack=unknown'; exit 1; }
      case "$meta" in 0:600:2:*) : ;; *) echo 'rebuild_ack=unknown'; exit 1 ;; esac
      size=${meta#0:600:2:}; size=${size%%:*}
      case "$size" in ''|*[!0-9]*|????*) echo 'rebuild_ack=unknown'; exit 1 ;; esac
      [ "$size" -le 256 ] || { echo 'rebuild_ack=unknown'; exit 1; }
      if awk -v boot="$B" -v token="$token" '
        NR==1 {if($0!="entered-v1") bad=1; next}
        NR==2 {if($0!=boot) bad=1; next}
        NR==3 {if($0!=token) bad=1; next}
        NR==4 || NR==5 {if($0 !~ /^[0-9]+$/ || length($0)>20 || $0 ~ /^0/) bad=1; next}
        {bad=1} END {if(NR!=5 || bad) exit 1}
      ' "$job/entered" 2>/dev/null; then entered=$((entered+1)); else echo 'rebuild_ack=unknown'; exit 1; fi
    done
    printf 'rebuild_ack_jobs=%s\nrebuild_ack_entered=%s\nrebuild_ack_unconfirmed=%s\n' "$jobs" "$entered" "$unknown" ;;
  *) exit 2 ;;
esac
