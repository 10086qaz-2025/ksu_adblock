#!/system/bin/sh
# Explicit independent skip policy. Does not grant accessibility or start workers.
DATA=${ADB_DATA:-/data/adb/ksu_adblock}
EXT=${ADB_EXT:-/data/media/0/Android/data/io.ksuadblock.skip/files}
PKG=io.ksuadblock.skip
I=$DATA/skip_independent
F=$DATA/skip_feature.off
M=$EXT/skip_off
L=$DATA/skip_control.lock

# Only empty regular files are owned by this protocol. Never follow a symlink.
kind() {
  if [ -L "$1" ]; then K=invalid
  elif [ -f "$1" ]; then
    if [ -s "$1" ]; then K=invalid; else K=present; fi
  elif [ -e "$1" ]; then K=invalid
  else K=absent; fi
}
installed() {
  packages=$(pm list packages "$PKG" 2>/dev/null) || return 1
  found=0
  [ -n "$packages" ] || return 0
  while IFS= read -r line; do
    case "$line" in
      package:*) name=${line#package:}; case "$name" in ''|*[!a-zA-Z0-9_.]*) return 1;; esac
        [ "$name" = "$PKG" ] && found=1 ;;
      *) return 1 ;;
    esac
  done <<EOF
$packages
EOF
  return 0
}
status() {
  kind "$I"; ik=$K
  kind "$F"; fk=$K
  kind "$M"; mk=$K
  mode=legacy; [ "$ik" = present ] && mode=independent
  state=unknown
  if [ "$ik" = invalid ] || [ "$fk" = invalid ] || [ "$mk" = invalid ]; then reason=invalid-marker
  elif [ -e "$L" ] || [ -L "$L" ]; then reason=transaction-or-lock
  elif [ ! -d "$DATA" ] || [ -L "$DATA" ] || [ ! -r "$DATA" ] || [ ! -x "$DATA" ]; then reason=directory-unavailable
  elif ! installed; then reason=package-query-failed
  elif [ "$found" != 1 ]; then reason=component-not-installed
  elif [ ! -d "$EXT" ] || [ -L "$EXT" ] || [ ! -r "$EXT" ] || [ ! -x "$EXT" ]; then reason=directory-unavailable
  elif [ "$mode" = legacy ]; then
    if [ "$fk" = absent ]; then reason=legacy-ready
    else reason=inconsistent-markers; fi
  elif [ "$fk" = present ] && [ "$mk" = present ]; then state=off; reason=markers-off
  elif [ "$fk" = absent ] && [ "$mk" = absent ]; then state=on; reason=policy-on
  else reason=inconsistent-markers; fi
  printf 'state=%s\nmode=%s\nreason=%s\nindependent_marker=%s\ngesture_off=%s\napk_off=%s\n' "$state" "$mode" "$reason" "$ik" "$fk" "$mk"
}
# Publish without replacing any existing object, using a private directory on
# the same filesystem and an atomic hard link. Fail rather than truncate.
create_marker() {
  target=$1; dir=${target%/*}
  kind "$target"; [ "$K" = present ] && return 0
  [ "$K" = absent ] || return 1
  stage=$(mktemp -d "$dir/.skip-control.XXXXXXXX") || return 1
  if ! (umask 077; : > "$stage/marker") || ! chmod 644 "$stage/marker" || ! ln "$stage/marker" "$target"; then
    rm -f "$stage/marker"; rmdir "$stage" 2>/dev/null; return 1
  fi
  rm -f "$stage/marker"; rmdir "$stage" || return 1
  kind "$target"; [ "$K" = present ]
}
remove_marker() {
  kind "$1"
  [ "$K" = absent ] && return 0
  [ "$K" = present ] || return 1
  rm "$1" || return 1
  kind "$1"; [ "$K" = absent ]
}
case "$1" in
  status) status ;;
  enable|disable)
    action=$1
    [ -d "$DATA" ] && [ ! -L "$DATA" ] || { echo 'error=data-directory-unavailable'; exit 1; }
    mkdir "$L" 2>/dev/null || { echo 'error=busy-or-stale-lock'; exit 1; }
    trap 'rmdir "$L" 2>/dev/null' EXIT
    trap 'exit 1' HUP INT TERM
    # Validate every pre-existing object before making any changes.
    for f in "$I" "$F" "$M"; do kind "$f"; [ "$K" != invalid ] || { echo 'error=invalid-marker'; exit 1; }; done
    [ -d "$EXT" ] && [ ! -L "$EXT" ] || { echo 'error=external-directory-unavailable'; exit 1; }
    installed || { echo 'error=package-query-failed'; exit 1; }
    [ "$found" = 1 ] || { echo 'error=component-not-installed'; exit 1; }
    # Keep gesture path disabled while changing the APK marker and publishing
    # independent policy. An interrupted transaction never reports on.
    create_marker "$F" || { echo 'error=gesture-off-write'; exit 1; }
    create_marker "$I" || { echo 'error=independent-write'; exit 1; }
    if [ "$action" = disable ]; then
      create_marker "$M" || { echo 'error=apk-off-write'; exit 1; }
    else
      # The APK marker is removed only for this explicit user operation.
      remove_marker "$M" || { echo 'error=apk-off-remove'; exit 1; }
      remove_marker "$F" || { echo 'error=gesture-off-remove'; exit 1; }
    fi
    rmdir "$L" || { echo 'error=lock-release'; exit 1; }
    trap - EXIT HUP INT TERM
    result=$(status); printf '%s\n' "$result"
    case "$action:$result" in enable:state=on*|disable:state=off*) exit 0;; *) echo 'error=verification-failed'; exit 1;; esac ;;
  *) echo 'usage: skip_control.sh status|enable|disable'; exit 2 ;;
esac
