#!/bin/sh
# Hermetic: all state and Android command mocks are under a temporary directory.
set -eu
root=$(mktemp -d) || exit 1
trap 'rm -rf "$root"' EXIT HUP INT TERM
mkdir -p "$root/data" "$root/ext" "$root/bin"
export ADB_DATA="$root/data" ADB_EXT="$root/ext" PATH="$root/bin:$PATH"
script=$(dirname "$0")/../scripts/skip_control.sh
printf '#!/bin/sh\necho package:io.ksuadblock.skip\n' > "$root/bin/pm"
chmod +x "$root/bin/pm"
check() { printf '%s\n' "$1" | grep -qx "$2" || { echo "missing $2: $1" >&2; exit 1; }; }
out=$(sh "$script" status); check "$out" state=unknown; check "$out" mode=legacy; check "$out" reason=legacy-ready
[ -z "$(ls -A "$root/data")" ] && [ -z "$(ls -A "$root/ext")" ]
printf '#!/bin/sh\nexit 0\n' > "$root/bin/pm"
out=$(sh "$script" status); check "$out" state=unknown; check "$out" reason=component-not-installed
if sh "$script" enable >/dev/null; then exit 1; fi
[ -z "$(ls -A "$root/data")" ]
printf '#!/bin/sh\necho package:io.ksuadblock.skip\n' > "$root/bin/pm"
rmdir "$root/ext"
out=$(sh "$script" status); check "$out" reason=directory-unavailable
mkdir "$root/ext"
: > "$root/ext/skip_off"
out=$(sh "$script" status); check "$out" reason=legacy-ready
out=$(sh "$script" disable); check "$out" state=off; check "$out" mode=independent
rm "$root/ext/skip_off" # Reinstallation may lose the external marker.
out=$(sh "$script" status); check "$out" state=unknown; check "$out" reason=inconsistent-markers
out=$(sh "$script" disable); check "$out" state=off
out=$(sh "$script" enable); check "$out" state=on
printf 'user data' > "$root/ext/skip_off"
out=$(sh "$script" status); check "$out" state=unknown; check "$out" reason=invalid-marker
if sh "$script" disable >/dev/null; then exit 1; fi
[ "$(cat "$root/ext/skip_off")" = 'user data' ]
if sh "$script" enable >/dev/null; then exit 1; fi
[ "$(cat "$root/ext/skip_off")" = 'user data' ]
rm "$root/ext/skip_off"; ln -s "$root/data/target" "$root/ext/skip_off"
if sh "$script" enable >/dev/null; then exit 1; fi
[ -L "$root/ext/skip_off" ]
rm "$root/ext/skip_off"
printf '#!/bin/sh\nexit 1\n' > "$root/bin/pm"
out=$(sh "$script" status); check "$out" state=unknown; check "$out" reason=package-query-failed
if sh "$script" enable >/dev/null; then exit 1; fi
printf '#!/bin/sh\necho package:other.app\n' > "$root/bin/pm"
if sh "$script" disable >/dev/null; then exit 1; fi
out=$(sh "$script" status); check "$out" reason=component-not-installed
mkdir "$root/data/skip_control.lock"
out=$(sh "$script" status); check "$out" reason=transaction-or-lock
if sh "$script" enable >/dev/null; then exit 1; fi
rmdir "$root/data/skip_control.lock"
printf '#!/bin/sh\necho package:io.ksuadblock.skip\n' > "$root/bin/pm"
: > "$root/data/skip_feature.off"
out=$(sh "$script" status); check "$out" reason=inconsistent-markers
printf 'skip control tests passed\n'
