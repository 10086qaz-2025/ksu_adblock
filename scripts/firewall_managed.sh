#!/system/bin/sh
# Only manage our tagged filter chain. Legacy rules and AppOps are not migrated.
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
MODDIR=${SELF%/scripts/*}
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
STATE=$DATA/firewall.managed.state
TOKEN=$DATA/firewall.managed.token
CHAIN=KSUADB_UPLOAD_V1
TARGETS='com.miui.guardprovider com.mobiletools.systemhelper'
umask 077

regular() { [ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -c '%u:%h' "$1" 2>/dev/null)" = "$(id -u):1" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
state_read() {
  if absent "$STATE"; then wanted=off; return 0; fi
  regular "$STATE" || return 1
  wanted=$(cat "$STATE") || return 1
  case "$wanted" in on|off|removed) return 0 ;; *) return 1 ;; esac
}
inactive() { ! absent "$MODDIR/remove" || ! absent "$MODDIR/disable"; }
state_write() {
  absent "$STATE" || regular "$STATE" || return 1
  _state_tmp=$(mktemp "$DATA/.fw-state.XXXXXXXX") || return 1
  if printf '%s\n' "$1" > "$_state_tmp" && mv -fT "$_state_tmp" "$STATE"; then return 0; fi
  rm -f "$_state_tmp"; return 1
}
token_read() {
  regular "$TOKEN" || return 1
  tag=$(cat "$TOKEN") || return 1
  printf '%s\n' "$tag" | grep -Eq '^ksuadb-v1-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
}
token_create() {
  if ! absent "$TOKEN"; then token_read; return; fi
  _id=$(cat /proc/sys/kernel/random/uuid) || return 1
  (set -C; printf 'ksuadb-v1-%s\n' "$_id" > "$TOKEN") || return 1
  token_read
}

# One package-manager snapshot, strictly parsed. User-0 UIDs only. An alias
# with the same UID (including an untrusted/non-target package) skips that UID.
resolve_targets() {
  # Android passes stdout to the package-manager service over Binder. A
  # module-private output file can be rejected by SELinux; a pipe works.
  _package_rows=$(cmd package list packages -U --user 0 2>/dev/null) || return 1
  awk -v targets="$TARGETS" '
    BEGIN {n=split(targets, a, " "); for(i=1;i<=n;i++) target[a[i]]=1}
    /^package:[A-Za-z0-9_.]+ uid:[0-9]+$/ {
      name=substr($1,9); uid=substr($2,5)+0
      if (name in seen) bad=1
      seen[name]=uid; owners[uid]++; next
    }
    {bad=1}
    END {
      if(bad || !NR) exit 1
      for(i=1;i<=n;i++) {uid=seen[a[i]]; if(uid>=10000 && uid<=99999 && owners[uid]==1) print uid}
    }' > "$work/uids" <<KSU_FW_PACKAGES
$_package_rows
KSU_FW_PACKAGES
}

backend() {
  case "$1" in
    4) ipt=iptables; restore=iptables-restore; nets='0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 255.255.255.255/32'; reject=icmp-port-unreachable ;;
    6) ipt=ip6tables; restore=ip6tables-restore; nets='::1/128 fc00::/7 fe80::/10 ff00::/8'; reject=icmp6-port-unreachable ;;
  esac
}
snapshot() {
  command -v "$ipt" >/dev/null 2>&1 && "$ipt" -w 3 -t filter -S > "$work/rules" 2>/dev/null || return 1
  # Emit nothing if absent; otherwise require the exact anchor, one sentinel,
  # and our tag on every rule. Never remove a reused name or a foreign jump.
  awk -v c="$CHAIN" -v tag="$tag" '
    function tagged( i,v) {for(i=3;i<NF;i++) if($i=="--comment") {v=$(i+1); gsub(/"/,"",v); if(v==tag && tag!="")return 1} return 0}
    $1=="-P" && $2=="OUTPUT" {output++; next}
    $1=="-N" && $2==c {decl++; next}
    $1=="-A" {
      if ($2==c) {
        if (!tagged()) bad=1
        if ($(NF-1)=="-j" && $NF=="RETURN" && NF==8) sentinel++
        line=$0; gsub("\"" tag "\"",tag,line)
        if(line !~ "^[A-Za-z0-9.:/,_ -]+$") bad=1
        owned[++n]=line; next
      }
      for(i=3;i<NF;i++) if(($i=="-j" || $i=="-g") && $(i+1)==c) {
        if($2!="OUTPUT" || $3!="-m" || $4!="comment" || $5!="--comment" || $i!="-j" || NF!=8 || i!=7 || !tagged()) bad=1
        anchors++; anchor="-A OUTPUT -m comment --comment " tag " -j " c
      }
    }
    END {
      if(output!=1 || bad || (decl+anchors+sentinel>0 && (decl!=1 || anchors!=1 || sentinel!=1)))exit 1
      if(anchors) print anchor
      for(i=1;i<=n;i++) print owned[i]
    }' "$work/rules" > "$work/owned"
}
present_rules() {
  [ -s "$work/owned" ]
}
rules_match() {
  # Match every effective managed rule, plus the exact total and ordering.
  # iptables -S may quote comments and elide a host prefix length.
  sed -e 's/"//g' -e 's@/32 @ @g' -e 's@/128 @ @g' "$work/owned" > "$work/canonical" || return 1
  awk -v c="$CHAIN" '$1=="-A" && $2=="OUTPUT" {ok=($(NF-1)=="-j" && $NF==c); exit} END{exit !ok}' "$work/rules" || return 1
  cmp -s "$work/canonical" "$work/expected"
}
expected_rules() {
  printf '%s\n' "-A OUTPUT -m comment --comment $tag -j $CHAIN"
  for net in $nets; do
    net=${net%/32}; net=${net%/128}
    printf '%s\n' "-A $CHAIN -d $net -m comment --comment $tag -j RETURN"
  done
  while IFS= read -r uid; do
    for proto in tcp udp; do
      printf '%s\n' "-A $CHAIN -p $proto -m owner --uid-owner $uid -m multiport --dports 80,443,8080,8443 -m comment --comment $tag -j REJECT --reject-with $reject"
    done
  done < "$work/uids"
  printf '%s\n' "-A $CHAIN -m comment --comment $tag -j RETURN"
}
family_apply() {
  backend "$1"
  snapshot || return 1
  _fw_previous=0; if present_rules; then _fw_previous=1; fi
  if [ "$2" = on ]; then
    expected_rules > "$work/expected" || return 1
    if rules_match; then return 0; fi
  else
    [ "$_fw_previous" = 1 ] || return 0
  fi
  command -v "$restore" >/dev/null 2>&1 || return 1
  {
    printf '%s\n' '*filter'
    if [ "$_fw_previous" = 1 ]; then
      # Delete exact matches, not a flush. If another writer inserts a rule or
      # reference after the snapshot, -X fails instead of deleting their rule.
      sed -e 's/^-A /-D /' "$work/owned"
      printf '%s\n' "-X $CHAIN"
    fi
    if [ "$2" = on ]; then
      printf '%s\n' "-N $CHAIN"
      # Insert the jump first in OUTPUT; RETURN never bypasses other policy.
      sed '1s/^-A OUTPUT /-I OUTPUT 1 /' "$work/expected"
    fi
    printf '%s\n' COMMIT
  } > "$work/txn" || return 1
  "$restore" --noflush -w 3 < "$work/txn" >/dev/null 2>&1 || return 1
  snapshot || return 1
  if [ "$2" = on ]; then rules_match; else ! present_rules; fi
}

reconcile() (
  . "$MODDIR/scripts/daemon_lock.sh" || exit 1
  daemon_claim firewall || exit 75
  state_read || exit 1
  if inactive; then wanted=off; fi
  if absent "$TOKEN" && [ "$wanted" != on ]; then exit 0; fi
  if [ "$wanted" = on ]; then token_create || exit 1; else token_read || exit 1; fi
  work=$(mktemp -d "$DATA/.fw-work.XXXXXXXX") || exit 1
  trap 'rm -f "$work/uids" "$work/rules" "$work/owned" "$work/canonical" "$work/expected" "$work/txn"; rmdir "$work"' EXIT
  resolved=1; apply=$wanted
  if [ "$wanted" = on ]; then
    if ! resolve_targets; then resolved=0; apply=off
    elif [ ! -s "$work/uids" ]; then apply=off; fi
  else apply=off; fi
  r4=0; r6=0
  family_apply 4 "$apply" && r4=1
  family_apply 6 "$apply" && r6=1
  settled=$apply
  # The two netfilter families aren't atomic as a pair. If either fails,
  # withdraw both owned sides; never report rollback that wasn't read back.
  if [ "$apply" = on ] && [ "$r4:$r6" != 1:1 ]; then
    settled=off
    family_apply 4 off || settled=unknown
    family_apply 6 off || settled=unknown
  fi
  printf 'desired=%s\nresolved=%s\nipv4=%s\nipv6=%s\napplied=%s\n' "$wanted" "$resolved" "$r4" "$r6" "$apply"
  printf 'settled=%s\n' "$settled"
  [ "$resolved:$r4:$r6" = 1:1:1 ]
)

kick() {
  _wait=0
  while :; do
    reconcile; _rc=$?
    [ "$_rc" = 75 ] && [ "$_wait" -lt 12 ] || return "$_rc"
    _wait=$((_wait+1)); sleep 1
  done
}

show_status() (
  state_read || { echo desired=unknown; exit 1; }
  printf 'desired=%s\n' "$wanted"
  if absent "$TOKEN"; then echo ipv4=unregistered; echo ipv6=unregistered; exit 0; fi
  token_read || { echo ipv4=unknown; echo ipv6=unknown; exit 1; }
  work=$(mktemp -d "$DATA/.fw-read.XXXXXXXX") || exit 1
  trap 'rm -f "$work/rules" "$work/owned" "$work/uids" "$work/expected" "$work/canonical"; rmdir "$work"' EXIT
  target_state=unknown
  if [ "$wanted" != on ]; then target_state=off
  elif resolve_targets; then if [ -s "$work/uids" ]; then target_state=on; else target_state=none; fi; fi
  printf 'targets=%s\n' "$target_state"
  for family in 4 6; do
    backend "$family"
    mode=unknown
    if snapshot; then
      if ! present_rules; then
        if [ "$target_state" = on ] && ! command -v "$restore" >/dev/null 2>&1; then mode=unsupported; else mode=off; fi
      elif [ "$target_state" = on ] && expected_rules > "$work/expected" && rules_match; then mode=on
      else mode=unconfirmed; fi
    fi
    printf 'ipv%s=%s\n' "$family" "$mode"
  done
)

[ ! -L "$DATA" ] || exit 1
case "$1" in
  status) show_status ;;
  enable|disable|remove|reset-removed)
    mkdir -p "$DATA" || exit 1
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim firewall_intent || exit 1
    state_read || exit 1
    if [ "$1" = reset-removed ]; then
      [ "$wanted" != removed ] || state_write off
      exit $?
    fi
    [ "$wanted" != removed ] || [ "$1" = remove ] || exit 1
    if [ "$1" = enable ]; then inactive && exit 1; next=on
    elif [ "$1" = remove ]; then next=removed
    else next=off; fi
    state_write "$next" || exit 1
    exec 9<&-
    if [ "$1" = remove ]; then
      kick
    else
      sh "$MODDIR/scripts/spawn.sh" "+$DATA/firewall.managed.log" sh "$SELF" kick >/dev/null 2>&1 || exit 1
      sh "$MODDIR/scripts/spawn.sh" "+$DATA/firewall.managed.log" sh "$SELF" watch >/dev/null 2>&1 || exit 1
      echo queued
    fi ;;
  reconcile) reconcile ;;
  kick) kick ;;
  ensure)
    state_read && [ "$wanted" = on ] && ! inactive || exit 0
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim firewall_watch || exit 0
    exec 9<&-
    sh "$MODDIR/scripts/spawn.sh" "+$DATA/firewall.managed.log" sh "$SELF" watch >/dev/null ;;
  watch)
    . "$MODDIR/scripts/daemon_lock.sh" || exit 1
    daemon_claim firewall_watch || exit 1
    while state_read && [ "$wanted" = on ] && ! inactive; do
      sh "$SELF" reconcile 9<&- >/dev/null 2>&1 || :
      sleep 45 9<&-
    done
    sh "$SELF" reconcile 9<&- ;;
  *) exit 2 ;;
esac
