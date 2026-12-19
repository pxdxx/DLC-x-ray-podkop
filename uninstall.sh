#!/bin/sh
# Returns the original podkop. xray-core stays: opkg remove xray-core

ROOT="${ROOT:-}"
BIN="$ROOT/usr/bin/podkop"
FACADE="$ROOT/usr/lib/podkop/sing_box_config_facade.sh"
UI="$ROOT/www/luci-static/resources/view/podkop/main.js"
BACKUP="$ROOT/usr/lib/podkop-xray-backup"

[ -z "$ROOT" ] && /etc/init.d/podkop stop

# After a podkop update the files are already original: then keep them
if grep -q 'podkop_xray.sh' "$BIN"; then
    [ -f "$BACKUP/podkop" ] && [ -f "$BACKUP/facade.sh" ] || {
        echo "ERROR: no backup in $BACKUP, reinstall podkop instead" >&2
        exit 1
    }
    cat "$BACKUP/podkop" > "$BIN" && cat "$BACKUP/facade.sh" > "$FACADE" || exit 1
fi
if [ -f "$BACKUP/main.js" ] && grep -q singbox.data.xray "$UI" 2> /dev/null; then
    cat "$BACKUP/main.js" > "$UI"
fi
# LuCI versions its scripts by the time of the package database: a new time makes
# browsers load the changed dashboard instead of their cached copy
for f in /lib/apk/db/installed /usr/lib/opkg/status; do
    [ -f "$ROOT$f" ] && touch "$ROOT$f"
done

rm -f "$ROOT/usr/lib/podkop/podkop_xray.sh" "$ROOT/usr/lib/podkop/podkop_xray_uninstall.sh" "$ROOT/etc/init.d/podkop-xray" "$ROOT/usr/bin/podkop-xray"
rm -rf "$BACKUP"
[ -z "$ROOT" ] && rm -rf /tmp/podkop-xray && /etc/init.d/podkop start
echo "Original podkop restored."
