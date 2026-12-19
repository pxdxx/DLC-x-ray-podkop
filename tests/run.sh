#!/bin/bash
# Usage: tests/run.sh DIR_WITH_PODKOP_SOURCES LINKS_FILE OUT_JSON [TEST...]
# Patches copies of podkop and builds the xray config with podkop's own URL code.
# OUT_JSON will hold real server IDs: keep it out of the project.
set -u
P="$(cd "$(dirname "$0")/.." && pwd)"; SRC="$1"; LINKS="$2"; OUT="$3"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
tree() {
    export ROOT="$TMP/$1"
    mkdir -p "$ROOT/usr/bin" "$ROOT/usr/lib/podkop" "$ROOT/etc/init.d"
    cp "$SRC/podkop.bin" "$ROOT/usr/bin/podkop"
    local f; for f in "$SRC"/*.sh.lib; do cp "$f" "$ROOT/usr/lib/podkop/$(basename "$f" .lib)"; done
}

test_install() {
    tree a
    sh "$P/install.sh" > /dev/null || fail install
    sh "$P/install.sh" | grep -q 'already patched' || fail "second install"
    local f; for f in "$ROOT/usr/bin/podkop" "$ROOT"/usr/lib/podkop/*.sh "$P"/files/* "$P"/*.sh; do bash -n "$f" || fail "syntax $f"; done
    sh "$P/uninstall.sh" > /dev/null || fail uninstall
    cmp "$SRC/podkop.bin" "$ROOT/usr/bin/podkop" &&
        cmp "$SRC/sing_box_config_facade.sh.lib" "$ROOT/usr/lib/podkop/sing_box_config_facade.sh" || fail "not restored"
}
test_unknown_version() {
    tree b
    sed -i 's/^    sing_box_init_config$/    other_name/' "$ROOT/usr/bin/podkop"
    cp "$ROOT/usr/bin/podkop" "$TMP/before"
    sh "$P/install.sh" > /dev/null 2>&1 && fail "unknown version accepted"
    cmp "$TMP/before" "$ROOT/usr/bin/podkop" || fail "unknown version changed"
    [ ! -e "$ROOT/usr/lib/podkop/podkop_xray.sh" ] || fail "files left behind"
}
test_config() {
    tree c
    sh "$P/install.sh" > /dev/null || fail install
    PX_DIR="$ROOT/px"; PX_BIN=/usr/bin/true; PX_SERVICE=/usr/bin/true
    sed -i "s#^PODKOP_LIB=.*#PODKOP_LIB='$ROOT/usr/lib/podkop'#" "$ROOT/usr/lib/podkop/sing_box_config_facade.sh"
    . "$ROOT/usr/lib/podkop/sing_box_config_facade.sh"; . "$ROOT/usr/lib/podkop/podkop_xray.sh"
    log() { :; }
    config_get() { eval "$1='${4:-}'"; }; config_get_bool() { eval "$1='${4:-}'"; }
    sing_box_cm_add_socks_outbound() { echo "socks $2 $4"; }
    sing_box_cm_add_vless_outbound() { echo "native $2"; }
    _add_outbound_security() { echo "$1"; }; _add_outbound_transport() { echo "$1"; }
    px_reset; local i=0 l
    while read -r l; do i=$((i + 1)); sing_box_cf_add_proxy_outbound "{}" "main-$i" "$l" ""; done < "$LINKS"
    px_start
    [ -s "$PX_CONFIG" ] || fail "no xray config"
    cp "$PX_CONFIG" "$OUT"
}
pids=""
[ $# -gt 3 ] && shift 3 || set -- test_install test_unknown_version test_config
for t in "$@"; do ( "$t" ) & pids="$pids $!"; done
rc=0; for p in $pids; do wait "$p" || rc=1; done
[ "$rc" = 0 ] && echo PASS || echo FAILED
exit "$rc"
