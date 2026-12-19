#!/bin/sh
# Installs podkop-xray over an installed podkop. Run on the router as root.

REPO="${REPO:-https://raw.githubusercontent.com/pxdxx/DLC-x-ray-podkop/main}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${ROOT:-}" # tests only
BIN="$ROOT/usr/bin/podkop"
LIB="$ROOT/usr/lib/podkop"
FACADE="$LIB/sing_box_config_facade.sh"
UI="$ROOT/www/luci-static/resources/view/podkop/main.js"
BACKUP="$ROOT/usr/lib/podkop-xray-backup"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

die() {
    echo "ERROR: $*" >&2
    echo "podkop was not changed." >&2
    exit 1
}

# edit FILE before|after|replace ANCHOR TEXTFILE: the anchor line must occur exactly once
edit() {
    local count
    count=$(grep -cxF -- "$3" "$1")
    if [ "$count" != "1" ]; then
        echo "Unexpected podkop version: '$3' found $count times" >&2
        return 1
    fi
    # ENVIRON, not -v: awk would expand the backslashes of the anchor
    ANCHOR="$3" awk -v where="$2" -v textfile="$4" '
        function put(  l) { while ((getline l < textfile) > 0) print l; close(textfile) }
        $0 != ENVIRON["ANCHOR"] { print; next }
        where == "after" { print }
        { put() }
        where == "before" { print }
    ' "$1" > "$1.new" && mv "$1.new" "$1"
}

patch_core() {
    echo '. "$PODKOP_LIB/podkop_xray.sh"' > "$WORK/t"
    edit "$WORK/podkop" after '. "$PODKOP_LIB/rulesets.sh"' "$WORK/t" || return 1
    echo '    px_reset' > "$WORK/t"
    edit "$WORK/podkop" before '    sing_box_init_config' "$WORK/t" || return 1
    echo '    px_start' > "$WORK/t"
    edit "$WORK/podkop" before '    /etc/init.d/sing-box start' "$WORK/t" || return 1
    echo '    px_stop' > "$WORK/t"
    edit "$WORK/podkop" after '    /etc/init.d/sing-box stop' "$WORK/t" || return 1
    cat > "$WORK/t" <<'EOF'

    if px_needs_xray "$url"; then
        px_add_outbound "$config" "$section" "$url"
        return
    fi
EOF
    edit "$WORK/facade.sh" after '    url=$(url_strip_fragment "$url")' "$WORK/t"
}

# The Xray row in "Services info" of the dashboard
patch_ui() {
    cat > "$WORK/t" <<'EOF'
    echo "{\"running\":$running,\"enabled\":$enabled,\"status\":\"$status\",\"dns_configured\":$dns_configured,\"xray\":$(px_status)}"
EOF
    edit "$WORK/podkop.ui" replace \
        '    echo "{\"running\":$running,\"enabled\":$enabled,\"status\":\"$status\",\"dns_configured\":$dns_configured}"' "$WORK/t" || return 1
    cat > "$WORK/t" <<'EOF'
        data: { singbox: singbox.data.running, podkop: podkop.data.enabled, xray: singbox.data.xray }
EOF
    edit "$WORK/main.js" replace \
        '        data: { singbox: singbox.data.running, podkop: podkop.data.enabled }' "$WORK/t" || return 1
    cat > "$WORK/t" <<'EOF'
        }
      },
      {
        key: "Xray",
        value: servicesInfoWidget.data.xray === 1 ? _("\u2714 Running") : servicesInfoWidget.data.xray === 0 ? _("\u2718 Stopped") : "\u2014",
        attributes: {
          class: servicesInfoWidget.data.xray === 1 ? "pdk_dashboard-page__widgets-section__item__row--success" : servicesInfoWidget.data.xray === 0 ? "pdk_dashboard-page__widgets-section__item__row--error" : ""
EOF
    edit "$WORK/main.js" after \
        '          class: servicesInfoWidget.data.singbox ? "pdk_dashboard-page__widgets-section__item__row--success" : "pdk_dashboard-page__widgets-section__item__row--error"' "$WORK/t"
}

# original FILE MARKER NAME: copies the unpatched FILE to $WORK/NAME
original() {
    if grep -q "$2" "$1"; then
        cp "$BACKUP/$3" "$WORK/$3"
    else
        cp "$1" "$WORK/$3"
    fi
}

[ -f "$BIN" ] && [ -f "$FACADE" ] || die "podkop is not installed"

# Run as a single downloaded script: fetch the rest
if [ ! -f "$HERE/files/podkop_xray.sh" ]; then
    HERE="$WORK/src"
    mkdir -p "$HERE/files"
    for f in files/podkop_xray.sh files/podkop-xray.init files/podkop-xray.bin uninstall.sh; do
        wget -q -O "$HERE/$f" "$REPO/$f" && [ -s "$HERE/$f" ] || die "cannot download $REPO/$f"
    done
fi

# Always patch the originals, so that running the installer again updates it
original "$BIN" podkop_xray.sh podkop && original "$FACADE" px_needs_xray facade.sh ||
    die "podkop is patched but $BACKUP is missing, reinstall podkop"
mkdir "$WORK/backup"
cp "$WORK/podkop" "$WORK/facade.sh" "$WORK/backup/"
patch_core || die "cannot patch podkop"

# The dashboard is optional: without it everything else still works
ui=0
if [ -f "$UI" ] && original "$UI" singbox.data.xray main.js; then
    cp "$WORK/main.js" "$WORK/backup/"
    cp "$WORK/podkop" "$WORK/podkop.ui"
    if patch_ui; then
        mv "$WORK/podkop.ui" "$WORK/podkop"
        ui=1
    fi
fi
[ "$ui" = 1 ] || echo "WARNING: the dashboard was not changed, it will not show Xray"

if [ -z "$ROOT" ] && [ ! -x /usr/bin/xray ]; then
    echo "Installing xray-core..."
    if command -v apk > /dev/null; then
        apk update && apk add xray-core
    else
        opkg update
        opkg install xray-core
    fi
    [ -x /usr/bin/xray ] || die "xray-core could not be installed"
fi

cp "$HERE/files/podkop_xray.sh" "$LIB/podkop_xray.sh" &&
    cp "$HERE/files/podkop-xray.init" "$ROOT/etc/init.d/podkop-xray" &&
    cp "$HERE/files/podkop-xray.bin" "$ROOT/usr/bin/podkop-xray" &&
    cp "$HERE/uninstall.sh" "$LIB/podkop_xray_uninstall.sh" &&
    chmod 755 "$ROOT/etc/init.d/podkop-xray" "$ROOT/usr/bin/podkop-xray" || die "cannot copy files"

mkdir -p "$BACKUP" && cp "$WORK"/backup/* "$BACKUP/" || die "backup failed"
# cat keeps the owner and mode of the original files
cat "$WORK/facade.sh" > "$FACADE" && cat "$WORK/podkop" > "$BIN" || {
    cat "$BACKUP/podkop" > "$BIN"
    cat "$BACKUP/facade.sh" > "$FACADE"
    die "patching failed, originals restored"
}
[ "$ui" = 1 ] && cat "$WORK/main.js" > "$UI"
# LuCI versions its scripts by the time of the package database: a new time makes
# browsers load the changed dashboard instead of their cached copy
for f in /lib/apk/db/installed /usr/lib/opkg/status; do
    [ -f "$ROOT$f" ] && touch "$ROOT$f"
done

echo "Installed. Undo: podkop-xray uninstall"
[ -n "$ROOT" ] && exit 0

echo "Restarting podkop..."
/etc/init.d/podkop restart
sleep 15
podkop-xray test || echo "No server answered. Details: podkop-xray log"
