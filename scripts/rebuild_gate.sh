#!/system/bin/sh
# Reserve at most one cooperative automatic rebuild per boot.  This is an
# attempt marker, not proof that the worker started or finished. Never remove
# a marker whose owner or state may be unknown.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
[ "$1" = claim ] && [ "$#" = 1 ] || exit 2
[ -d "$DATA" ] && [ ! -L "$DATA" ] || { echo 'rebuild_auto=unknown'; exit 1; }
meta=$(stat -c '%u:%a' "$DATA" 2>/dev/null) || { echo 'rebuild_auto=unknown'; exit 1; }
case "$meta" in 0:[0-7][0145][0145]) ;; *) echo 'rebuild_auto=unknown'; exit 1 ;; esac
boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) || boot=
printf '%s\n' "$boot" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' || { echo 'rebuild_auto=unknown'; exit 1; }
# A previous version's current-boot autoheal marker can represent a still
# running worker; leave it untouched and do not create another request.
for legacy in "$DATA/.autoheal.tried" "$DATA/.autoheal.tried.$boot"; do
  if [ -e "$legacy" ] || [ -L "$legacy" ]; then echo 'rebuild_auto=unconfirmed'; exit 1; fi
done
marker=$DATA/.rebuild-auto-attempt.$boot
(umask 077; mkdir "$marker") 2>/dev/null || { echo 'rebuild_auto=unconfirmed'; exit 1; }
echo 'rebuild_auto=claimed'
