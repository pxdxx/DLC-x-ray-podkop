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
    UI="$ROOT/www/luci-static/resources/view/podkop/main.js"; mkdir -p "$(dirname "$UI")"; cp "$SRC/main.js" "$UI"
    cp "$SRC/podkop.bin" "$ROOT/usr/bin/podkop"
    local f; for f in "$SRC"/*.sh.lib; do cp "$f" "$ROOT/usr/lib/podkop/$(basename "$f" .lib)"; done
}

# The real status function of podkop feeds the real widget code
check_ui() {
    local json
    json=$(
        pgrep() { :; }; sing-box() { echo "sing-box version 1"; }; uci() { :; }; 
        eval "px_status() { echo $1; }"
        eval "$(sed -n '/^get_sing_box_status()/,/^}/p' "$ROOT/usr/bin/podkop")"; get_sing_box_status
    )
    node - "$UI" "$json" "$1" <<'EOF' || fail "dashboard, xray=$1"
const [, , file, json, want] = process.argv, src = require("fs").readFileSync(file, "utf8");
new Function(src);
const fn = (n) => { const i = src.indexOf("async function " + n + "("); return src.slice(i, src.indexOf("\n}\n", i) + 3); };
let state, items;
const ok = (data) => async () => ({ success: true, data });
const run = new Function("store", "PodkopShellMethods", "logger", "document", "renderWidget", "_",
  fn("fetchServicesInfo") + fn("renderServicesInfoWidget") + "return async () => { await fetchServicesInfo(); await renderServicesInfoWidget(); }");
run({ set: (s) => (state = s), get: () => state }, { getStatus: ok({ enabled: 1 }), getSingBoxStatus: ok(JSON.parse(json)) },
  { debug() {} }, { getElementById: () => ({ replaceChildren() {} }) }, (w) => (items = w.items), (s) => s)().then(() => {
  const exp = { 1: "\u2714 Running", 0: "\u2718 Stopped", "-1": "\u2014" }[want];
  if (items.length !== 3 || items[2].key !== "Xray" || items[2].value !== exp || items[1].key !== "Sing-box") { console.error(items); process.exit(1); }
});
EOF
}

test_install() {
    tree a
    sh "$P/install.sh" > /dev/null || fail install
    cp "$ROOT/usr/bin/podkop" "$TMP/first"
    local st="$ROOT/usr/lib/opkg/status"; mkdir -p "$(dirname "$st")"; echo pkg > "$st"; touch -d 2020-01-01 "$st"
    sh "$P/install.sh" > /dev/null || fail "second install"
    cmp "$TMP/first" "$ROOT/usr/bin/podkop" || fail "second install changed the result"
    [ "$(date -r "$st" +%Y)" != 2020 ] && [ "$(cat "$st")" = pkg ] || fail "LuCI cache version"
    local f; for f in "$ROOT/usr/bin/podkop" "$ROOT"/usr/lib/podkop/*.sh "$P"/files/* "$P"/*.sh; do bash -n "$f" || fail "syntax $f"; done
    local n; for n in -1 0 1; do check_ui "$n"; done
    sh "$P/uninstall.sh" > /dev/null || fail uninstall
    cmp "$SRC/main.js" "$UI" || fail "dashboard not restored"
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
# V1: a folder with an older release to update from
test_update() {
    [ -n "${V1:-}" ] || return 0
    tree d
    sh "$V1/install.sh" > /dev/null || fail "old install"
    sh "$P/install.sh" > /dev/null || fail update
    check_ui 1
    sh "$P/uninstall.sh" > /dev/null || fail uninstall
    cmp "$SRC/podkop.bin" "$ROOT/usr/bin/podkop" && cmp "$SRC/main.js" "$UI" || fail "not restored after update"
}
# Another dashboard version: no Xray row, the rest is installed
test_unknown_ui() {
    tree e
    sed -i 's/podkop: podkop.data.enabled }/podkop: 1 }/' "$UI"; cp "$UI" "$TMP/ui"
    sh "$P/install.sh" 2> /dev/null | grep -q WARNING || fail "no dashboard warning"
    cmp "$TMP/ui" "$UI" || fail "unknown dashboard changed"
    grep -q px_start "$ROOT/usr/bin/podkop" || fail "podkop not patched"
    grep -q 'px_status' "$ROOT/usr/bin/podkop" && fail "half of the dashboard patch applied"
    return 0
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
[ $# -gt 3 ] && shift 3 || set -- test_install test_unknown_version test_update test_unknown_ui test_config
for t in "$@"; do ( "$t" ) & pids="$pids $!"; done
rc=0; for p in $pids; do wait "$p" || rc=1; done
[ "$rc" = 0 ] && echo PASS || echo FAILED
exit "$rc"
