#!/system/bin/sh
MODDIR=${MODDIR:-${0%/*}}
chmod 755 "$MODDIR/service.sh" 2>/dev/null
chmod 755 "$MODDIR/uninstall.sh" 2>/dev/null
if [ -f "$MODDIR/config.prop" ]; then
    tr -d '\r' < "$MODDIR/config.prop" > "$MODDIR/config.prop.tmp" 2>/dev/null
    mv "$MODDIR/config.prop.tmp" "$MODDIR/config.prop" 2>/dev/null
    chmod 644 "$MODDIR/config.prop" 2>/dev/null
fi
exit 0
