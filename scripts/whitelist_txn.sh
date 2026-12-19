# POSIX sh library. Caller must hold $DATA/build.lock throughout.
# No automatic recovery and no power-loss/fsync guarantee. Backup mode is
# preserved with cp -p; ACLs and extended attributes are not guaranteed.
# A nonzero result saying "committed; cleanup incomplete" means the four
# replacements already happened: callers must not blindly replay the commit.

wl_txn_pending() {
    [ -n "${DATA:-}" ] && { [ -e "$DATA/.whitelist.pending" ] || [ -L "$DATA/.whitelist.pending" ]; }
}

wl_txn_commit() (
    umask 077
    case ${DATA:-} in /*) ;; *) echo 'whitelist transaction: DATA must be an absolute path' >&2; return 1;; esac
    if [ "$#" -ne 3 ] || [ ! -d "$DATA" ]; then
        echo 'whitelist transaction: expected three input files and an existing DATA directory' >&2; return 1
    fi
    _wt_p=$DATA/.whitelist.pending
    # Probe the exact required move operation before creating pending. Both
    # files and their private container belong exclusively to this probe.
    _wt_probe=$(mktemp -d "$DATA/.whitelist.probe.XXXXXXXXXX") || {
        echo 'whitelist transaction: cannot create mv probe' >&2; return 1;
    }
    _wt_probe_ok=0
    if printf '%s' source > "$_wt_probe/source" &&
       printf '%s' destination > "$_wt_probe/destination" &&
       mv -fT "$_wt_probe/source" "$_wt_probe/destination" &&
       [ ! -e "$_wt_probe/source" ] && [ ! -L "$_wt_probe/source" ] &&
       [ "$(command cat "$_wt_probe/destination")" = source ]; then
        _wt_probe_ok=1
    fi
    if ! rm -f "$_wt_probe/source" "$_wt_probe/destination" || ! rmdir "$_wt_probe"; then
        echo "whitelist transaction: mv probe cleanup failed; inspect $_wt_probe" >&2; return 1
    fi
    if [ "$_wt_probe_ok" -ne 1 ]; then
        echo 'whitelist transaction: mv -fT is unavailable or incompatible' >&2; return 1
    fi
    if ! mkdir "$_wt_p" 2>/dev/null; then
        echo "whitelist transaction: cannot reserve pending; inspect $_wt_p" >&2; return 1
    fi
    _wt_fail() { echo "whitelist transaction: $1; preserve and inspect $_wt_p" >&2; return 1; }
    # Avoid symlinks, special files, and directories, including dangling links.
    _wt_input() {
        [ ! -L "$1" ] && [ -f "$1" ] && [ -r "$1" ]
    }
    for _wt_s in "$1" "$2" "$3"; do
        _wt_input "$_wt_s" || { _wt_fail 'invalid input file'; return 1; }
    done
    for _wt_n in whitelist.txt whitelist.default.disabled whitelist.manual.txt whitelist.init; do
        _wt_f=$DATA/$_wt_n
        if [ -L "$_wt_f" ]; then
            _wt_fail "unsafe target $_wt_f"; return 1
        elif [ -e "$_wt_f" ]; then
            [ -f "$_wt_f" ] && [ -r "$_wt_f" ] || { _wt_fail "unsafe target $_wt_f"; return 1; }
            cp -p "$_wt_f" "$_wt_p/old.$_wt_n" && cmp -s "$_wt_f" "$_wt_p/old.$_wt_n" &&
                : > "$_wt_p/present.$_wt_n" || { _wt_fail "backup failed for $_wt_f"; return 1; }
        else
            : > "$_wt_p/absent.$_wt_n" || { _wt_fail "cannot record absence of $_wt_f"; return 1; }
        fi
    done
    for _wt_pair in 1 2 3; do
        case $_wt_pair in
            1) _wt_s=$1; _wt_n=whitelist.txt;;
            2) _wt_s=$2; _wt_n=whitelist.default.disabled;;
            3) _wt_s=$3; _wt_n=whitelist.manual.txt;;
        esac
        case $_wt_s in -*) _wt_s=./$_wt_s;; esac
        cp "$_wt_s" "$_wt_p/new.$_wt_n" && cmp -s "$_wt_s" "$_wt_p/new.$_wt_n" || {
            _wt_fail "staging failed for $_wt_n"; return 1;
        }
    done
    : > "$_wt_p/new.whitelist.init" && : > "$_wt_p/prepared" || {
        _wt_fail 'cannot prepare transaction'; return 1;
    }
    for _wt_n in whitelist.txt whitelist.default.disabled whitelist.manual.txt whitelist.init; do
        mv -fT "$_wt_p/new.$_wt_n" "$DATA/$_wt_n" || {
            _wt_fail "replacement failed for $_wt_n"; return 1;
        }
    done
    # Reserve a private, unique container with mkdir; moving into its empty
    # namespace cannot overwrite an existing completed transaction.
    _wt_c=$(mktemp -d "$DATA/.whitelist.completed.XXXXXXXXXX") || {
        _wt_fail 'cannot reserve completed location'; return 1;
    }
    if ! mv -fT "$_wt_p" "$_wt_c/txn"; then
        echo "whitelist transaction: cannot move pending to $_wt_c/txn; preserve $_wt_p and $_wt_c" >&2
        return 1
    fi
    _wt_p=$_wt_c/txn
    # Remove only names owned by this transaction. Unknown entries remain.
    for _wt_n in whitelist.txt whitelist.default.disabled whitelist.manual.txt whitelist.init; do
        rm -f "$_wt_p/old.$_wt_n" "$_wt_p/present.$_wt_n" "$_wt_p/absent.$_wt_n" "$_wt_p/new.$_wt_n" || {
            echo "whitelist transaction: committed; cleanup incomplete at $_wt_p; do not blindly replay" >&2; return 1;
        }
    done
    rm -f "$_wt_p/prepared" && rmdir "$_wt_p" && rmdir "$_wt_c" || {
        echo "whitelist transaction: committed; cleanup incomplete at $_wt_p; do not blindly replay" >&2; return 1;
    }
    return 0
)
