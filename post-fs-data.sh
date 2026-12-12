#!/system/bin/sh
# Boot-safety: if 3 boots in a row never finish, disable this module.
MODDIR=${0%/*}
DATA=/data/adb/ksu_adblock
mkdir -p $DATA
n=$(cat $DATA/boot_count 2>/dev/null); n=$((${n:-0}+1))
echo $n > $DATA/boot_count
if [ $n -ge 3 ]; then
  touch $MODDIR/disable
  printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' > $MODDIR/system/etc/hosts
  echo 0 > $DATA/boot_count
  echo "$(date '+%F %T') auto-disabled: boot did not complete $n times in a row" >> $DATA/safety.log
fi
