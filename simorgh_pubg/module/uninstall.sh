#!/system/bin/sh
MODDIR=$(cd "${0%/*}" && pwd)
sh "$MODDIR/engine.sh" revert
case $MODDIR in
  */plugins/simorgh_pubg) rm -rf "${MODDIR%/plugins/*}/simorgh_pubg_data" ;;
esac
