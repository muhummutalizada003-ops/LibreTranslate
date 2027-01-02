#!/system/bin/sh
MODDIR=$(cd "${0%/*}" && pwd)
sh "$MODDIR/engine.sh" status
