# Incident: Trackpad Taps Work, Pointer Motion Dead (2026-12-12)

## Symptoms
- Trackpad stopped moving the pointer; taps/clicks still registered.
- Device still enumerated: `05ac:0340 Apple Internal Keyboard / Trackpad` on `7-5` (t2bce_vhci), `input/event16`.
- USB `power/control=on`, `runtime_status=active` (NOT the autosuspend failure mode in `pmfix/`).
- GNOME `send-events=enabled`; no kernel errors in `journalctl -k`.

## Fix (worked)
```
sudo bash pmfix/rebind-trackpad.sh
```
Unbinds/rebinds each `usbhid` interface of `05ac:0340` with 5s timeouts.

## Gotchas
- A bare `echo 7-5:1.2 | sudo tee .../usbhid/unbind` **hung for 5+ minutes** (likely a blocked unbind, or an unseen password prompt). Use the script (it has timeouts) rather than a raw `tee`.
- Agent sandboxes cannot use sudo; the user must run the fix.
- `libinput-tools` is not installed (`libinput debug-events` unavailable).
- Root cause not identified (likely stuck HID/multitouch state on the T2 virtual USB device). Not persistent; a reboot also clears it.

## Escalation if rebind fails
1. `sudo modprobe -r hid_multitouch hid_magicmouse; sudo modprobe hid_multitouch`
2. `sudo modprobe -r t2bce_vhci && sudo modprobe t2bce_vhci` (keyboard/Touch Bar/audio blink)
3. Reboot.

## Rollback
Nothing persistent was changed; a reboot restores default bindings.
