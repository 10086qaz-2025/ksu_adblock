#!/system/bin/sh
# One Android run. Installed module and user state are read-only; all writes
# are confined to a new private test directory. Never reconfigure netfilter,
# grant accessibility, disable packages, change mounts, or use the network.
umask 077
live=/data/adb/modules/ksu_adblock
real=/data/adb/ksu_adblock
[ "$(id -u)" = 0 ] && [ -f "$live/module.prop" ] || exit 2
version=$(awk -F= '$1=="versionCode" {print $2}' "$live/module.prop")
case "$version" in 221|222|223|224|225|226|227|228|229|230|231|232|233|234|235|236|237|238|239|240|241|242|243|244|245|246|247|248|249|250|251|252|253|254|255) ;; *) echo unsupported_module_version; exit 2 ;; esac
printf 'module_version_code=%s\n' "$version"
temp=$(mktemp -d /data/local/tmp/ksu-ui-audit.XXXXXXXX) || exit 2
case "$temp" in /data/local/tmp/ksu-ui-audit.*) [ "$(readlink -f "$temp")" = "$temp" ] || exit 2 ;; *) exit 2 ;; esac
trap 'case "$temp" in /data/local/tmp/ksu-ui-audit.*) [ "$(readlink -f "$temp")" != "$temp" ] || rm -rf -- "$temp";; esac' EXIT
trap 'exit 1' HUP INT TERM
lab=$temp/module
data=$temp/state
mkdir -p "$lab/scripts" "$lab/rules" "$lab/system/etc" "$data" "$temp/ext" "$temp/app" || exit 2
for s in adblock blacklist whitelist_txn power powerlib skipapk skiprules skip_control learn; do
  [ -f "$live/scripts/$s.sh" ] && [ ! -L "$live/scripts/$s.sh" ] || exit 2
  cp "$live/scripts/$s.sh" "$lab/scripts/$s.sh" || exit 2
done

export ADB_DATA="$data" ADB_HOSTS="$lab/system/etc/hosts" ADB_EXT="$temp/ext"
export ADB_NO_MOUNT=1 ADB_UPGRADE_RULES=1 APP_ROOT="$temp/app"
run() { s=$1; shift; sh "$lab/scripts/$s.sh" "$@"; }
b64() { printf '%s\n' "$1" | base64 | tr -d '\r\n'; }
check_result() (
  key=$1; shift
  if "$@" > "$temp/result" 2>&1; then printf '%s=PASS\n' "$key"
  else printf '%s=FAIL\n' "$key"; tail -n 2 "$temp/result"; exit 1; fi
)

# Observe the actual configuration without changing it.
live_home() {
  [ -f "$real/hosts.full" ] && [ -r /system/etc/hosts ] || return 1
  printf 'rules_revision='; head -n 1 "$real/build.rev" 2>/dev/null || :
  printf 'saved_rules='; grep -c '^0\.0\.0\.0 ' "$real/hosts.full" || :
  printf 'visible_rules='; grep -c '^0\.0\.0\.0 ' /system/etc/hosts || :
  if cmp -s "$real/hosts.full" /system/etc/hosts; then echo live_system_rules=match
  else echo live_system_rules=different; fi
}
live_home
for f in sources.conf whitelist.txt blacklist.txt monitor_apps.txt; do
  if [ -r "$real/$f" ] && [ -f "$real/$f" ]; then
    awk -v label="$f" 'NF && $0 !~ /^#/ {n++} END{print label "_rows=" n+0}' "$real/$f"
  fi
done

printf '%s\n' 'fixture|1|Fixture|builtin:rules/fixture.list' > "$lab/rules/sources.default"
printf '%s\n' 'ads.fixture.test' 'other.fixture.test' > "$lab/rules/fixture.list"
printf '\n' > "$data/blacklist.txt"

rule_rebuild() {
  run adblock rebuild && grep -qx '0.0.0.0 ads.fixture.test' "$ADB_HOSTS" && cmp -s "$ADB_HOSTS" "$data/hosts.full"
}
rule_toggle() {
  run adblock source_set fixture 0 && run adblock sources | grep -q '^fixture|0|' || return 1
  run adblock source_set fixture 1 && run adblock sources | grep -q '^fixture|1|'
}
white_roundtrip() {
  run adblock wl_save "$(b64 'ads.fixture.test')" &&
    grep -qxF 'ads.fixture.test' "$data/whitelist.txt" &&
    [ "$(run adblock check ads.fixture.test)" = 'ALLOWED' ]
}
black_roundtrip() {
  old=$(base64 "$data/blacklist.txt" | tr -d '\r\n')
  run blacklist save "$old" "$(b64 'extra.fixture.test')" &&
    run blacklist read | grep -qx 'BLACKLIST-END' || return 1
  run adblock rebuild && [ "$(run adblock check extra.fixture.test)" = 'BLOCKED' ]
}
power_roundtrip() {
  run power set_mode saver && run power get | grep -qx 'mode=saver' || return 1
  run power reset && run power get | grep -qx 'mode=adaptive'
}
skip_synchronization() {
  printf '%s\n' 'io.ksuadblock.skip|synthetic-button' > "$data/skip_rules.txt" || return 1
  [ "$(run skipapk sync)" = synced ] && cmp -s "$data/skip_rules.txt" "$ADB_EXT/skip_rules.txt"
}
scan_apk() {
  TEST_APK=$(pm path io.ksuadblock.skip 2>/dev/null | awk '/^package:/{sub(/^package:/,""); print; exit}')
  [ -n "$TEST_APK" ] && [ -r "$TEST_APK" ] || return 1
  export TEST_APK
  printf '%s\n' io.ksuadblock.skip > "$data/monitor_apps.txt" || return 1
  run learn scanall && [ -f "$data/scan/io.ksuadblock.skip.txt" ] && [ -s "$data/last_scan" ]
}
failed=0
check_result home_offline_rebuild rule_rebuild || failed=1
check_result rules_source_toggle rule_toggle || failed=1
check_result lists_whitelist_roundtrip white_roundtrip || failed=1
check_result lists_blacklist_roundtrip black_roundtrip || failed=1
check_result home_power_roundtrip power_roundtrip || failed=1
check_result apps_skip_sync skip_synchronization || failed=1
check_result apps_monitor_scan scan_apk || failed=1
echo 'not_exercised=live_firewall,force_mount,live_accessibility,permissions_reset,uninstall,data_clear'
exit "$failed"
