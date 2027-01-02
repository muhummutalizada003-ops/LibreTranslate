# Sourced by the AxManager installer: use abort, never exit.
[ "$API" -ge 34 ] || abort "! Android 14 or newer is required"
ui_print "- Phone: $(getprop ro.product.model), Android $(getprop ro.build.version.release)"
ui_print "- Installed. Re-ignite, then open the WebUI."
