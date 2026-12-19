#!/bin/sh
# Installs podkop-xray over an installed podkop. Run on the router as root.

REPO="${REPO:-https://raw.githubusercontent.com/pxdxx/DLC-x-ray-podkop/main}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${ROOT:-}" # tests only
BIN="$ROOT/usr/bin/podkop"
LIB="$ROOT/usr/lib/podkop"
FACADE="$LIB/sing_box_config_facade.sh"
BACKUP="$ROOT/usr/lib/podkop-xray-backup"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

die() {
    echo "ERROR: $*" >&2
    echo "podkop was not changed." >&2
    exit 1
}

# insert FILE before|after ANCHOR TEXTFILE: the anchor line must occur exactly once
insert() {
    local count
    count=$(grep -cxF -- "$3" "$1")
    [ "$count" = "1" ] || die "unexpected podkop version: '$3' found $count times in $1"
    awk -v where="$2" -v anchor="$3" -v textfile="$4" '
        function put(  l) { while ((getline l < textfile) > 0) print l; close(textfile) }
        $0 == anchor && where == "before" { put() }
        { print }
        $0 == anchor && where == "after" { put() }
    ' "$1" > "$1.new" && mv "$1.new" "$1" || die "cannot patch $1"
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

if grep -q 'podkop_xray.sh' "$BIN"; then
    echo "podkop is already patched, updating the module only"
else
    cp "$BIN" "$WORK/podkop"
    cp "$FACADE" "$WORK/facade"

    echo '. "$PODKOP_LIB/podkop_xray.sh"' > "$WORK/t1"
    insert "$WORK/podkop" after '. "$PODKOP_LIB/rulesets.sh"' "$WORK/t1"
    echo '    px_reset' > "$WORK/t2"
    insert "$WORK/podkop" before '    sing_box_init_config' "$WORK/t2"
    echo '    px_start' > "$WORK/t3"
    insert "$WORK/podkop" before '    /etc/init.d/sing-box start' "$WORK/t3"
    echo '    px_stop' > "$WORK/t4"
    insert "$WORK/podkop" after '    /etc/init.d/sing-box stop' "$WORK/t4"
    cat > "$WORK/t5" <<'EOF'

    if px_needs_xray "$url"; then
        px_add_outbound "$config" "$section" "$url"
        return
    fi
EOF
    insert "$WORK/facade" after '    url=$(url_strip_fragment "$url")' "$WORK/t5"
fi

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

if [ -f "$WORK/podkop" ]; then
    mkdir -p "$BACKUP" && cp -p "$BIN" "$BACKUP/podkop" && cp -p "$FACADE" "$BACKUP/facade.sh" || die "backup failed"
    # cat keeps the owner and mode of the original files
    cat "$WORK/facade" > "$FACADE" && cat "$WORK/podkop" > "$BIN" || {
        cp -p "$BACKUP/podkop" "$BIN"
        cp -p "$BACKUP/facade.sh" "$FACADE"
        die "patching failed, originals restored"
    }
fi

echo "Installed. Undo: podkop-xray uninstall"
[ -n "$ROOT" ] && exit 0

echo "Restarting podkop..."
/etc/init.d/podkop restart
sleep 15
podkop-xray test || echo "No server answered. Details: podkop-xray log"
