#!/usr/bin/env bash
# Rebind the T2 Apple Internal Keyboard/Trackpad (05ac:0340) HID interfaces.
# Usage: sudo bash pmfix/rebind-trackpad.sh
# Rollback: none needed (non-persistent; a reboot restores default bindings).
set -u
[ "$(id -u)" -eq 0 ] || { echo "Run with sudo"; exit 1; }

drv=/sys/bus/usb/drivers/usbhid
found=0
for dev in /sys/bus/usb/devices/*; do
  [ -f "$dev/idVendor" ] || continue
  [ "$(cat "$dev/idVendor")" = 05ac ] && [ "$(cat "$dev/idProduct")" = 0340 ] || continue
  found=1
  for intf in "$dev":*; do
    name=$(basename "$intf")
    [ -e "$drv/$name" ] || continue
    echo "Rebinding $name"
    timeout 5 bash -c "echo $name > $drv/unbind" || echo "  unbind timed out/failed"
    sleep 1
    timeout 5 bash -c "echo $name > $drv/bind" || echo "  bind timed out/failed"
  done
done
[ "$found" -eq 1 ] || echo "Trackpad device 05ac:0340 not found"
echo "Done."
