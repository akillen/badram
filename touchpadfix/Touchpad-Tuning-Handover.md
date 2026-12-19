# Apple T2 MacBook Pro (`MacBookPro16,1`) Touchpad & Disable-While-Typing Tuning Runbook

This document details the root causes, libinput device quirks, GNOME Wayland settings, calibration procedures, and rollback steps for improving palm rejection, tap-and-click behavior, and Disable-While-Typing (DWT) on the 2019 16-inch Apple MacBook Pro (`MacBookPro16,1`).

---

## 1. Hardware & Input Stack Summary

* **Machine:** 2019 16" MacBook Pro (`MacBookPro16,1`), Ubuntu 26.04 LTS (`resolute`), `linux-t2` kernel, GNOME Wayland (`Mutter`).
* **Trackpad:** `Apple Inc. Apple Internal Keyboard / Trackpad`, USB `05ac:0340` over `t2bce_vhci`, kernel driver `hid_magicmouse` (e.g., `/dev/input/event16`).
  * Physical dimensions: `ID_INPUT_WIDTH_MM=160`, `ID_INPUT_HEIGHT_MM=100`.
  * Udev classification: `ID_INPUT_TOUCHPAD_INTEGRATION=internal`.
  * Multitouch capabilities: reports `ABS_MT_TOUCH_MAJOR`, `ABS_MT_TOUCH_MINOR`, and `ABS_MT_PRESSURE`.
* **Keyboard:** Internal Apple keyboard (e.g., `/dev/input/event14`) is grabbed by **`keyd`** (`keyd.rvaiya`) and re-emitted via the virtual uinput device **`keyd virtual keyboard`** (`0fac:0ade`, e.g., `/dev/input/event17`).

---

## 2. Root Causes

### 1. `keyd` Breaks Disable-While-Typing (DWT)
`libinput` only enables Disable-While-Typing (`disable-while-typing=true`) between an **internal** touchpad and keyboards marked as **internal**. Because `keyd` grabs the physical Apple keyboard and injects events through `keyd virtual keyboard` (`0fac:0ade`), which lacks `AttrKeyboardIntegration=internal`, `libinput` treats it as an external USB keyboard and **DWT never triggers while typing**.

### 2. Legacy `[Apple Touchpads USB]` Fallback for `05ac:0340`
Upstream `/usr/share/libinput/50-system-apple.quirks` (in `libinput` `1.31.1-1ubuntu1.2`) has no explicit rule for `05AC:0340`. Consequently, the `160x100 mm` Force Touch trackpad falls back to the generic `[Apple Touchpads USB]` profile intended for older non-Force-Touch hardware:
* `AttrSizeHint=104x75` (incorrect physical size)
* `AttrTouchSizeRange=150:130` (much coarser than the `hid_magicmouse` touch-size scale)
* `AttrPalmSizeThreshold=1600` (too high for reliable edge/palm rejection)
* Missing `AttrThumbSizeThreshold` and `AttrPalmPressureThreshold`

By contrast, Apple Force Touch / Magic Trackpad v2 (`05AC:0265`) uses `AttrTouchSizeRange=20:10`, `AttrPalmSizeThreshold=900`, `AttrThumbSizeThreshold=800`, and `AttrPalmPressureThreshold=190`.

### 3. GNOME `tap-and-drag` Causing Accidental Selections
With GNOME's default `tap-and-drag=true`, brief accidental taps or double-taps while resting thumbs or moving the cursor trigger unintended text selection, window drags, and misclicks.

---

## 3. Configuration Applied

### A. `/etc/libinput/local-overrides.quirks`
Installed from [`local-overrides.quirks`](local-overrides.quirks):

```ini
[Keyd Virtual Keyboard]
MatchUdevType=keyboard
MatchName=keyd virtual keyboard
AttrKeyboardIntegration=internal

[Apple Internal Trackpad (MacBookPro16,1)]
MatchUdevType=touchpad
MatchBus=usb
MatchVendor=0x05AC
MatchProduct=0x0340
AttrSizeHint=160x100
AttrTouchSizeRange=160:120
AttrPalmSizeThreshold=900
AttrThumbSizeThreshold=800
AttrPalmPressureThreshold=190
```

### B. GNOME Touchpad `gsettings` (`org.gnome.desktop.peripherals.touchpad`)

| Key | Value | Purpose |
| :--- | :--- | :--- |
| `tap-to-click` | `true` | Keep light tap-to-click enabled |
| `tap-and-drag` | `false` | Prevent accidental tap-drag selections/window grabs |
| `tap-and-drag-lock` | `false` | Disable drag-lock continuation |
| `disable-while-typing` | `true` | Enable DWT (now effective via `keyd` internal quirk) |
| `click-method` | `'fingers'` | Multi-finger click areas (2-finger right-click) |

*(Note: `natural-scroll` is intentionally left untouched to preserve the user's `false` setting.)*

---

## 4. How to Apply & Verify

1. **Apply the configuration:**
   ```bash
   sudo ./fix-t2-touchpad.sh
   ```
   *(Wrapper for [`apply-touchpad-fix.sh`](apply-touchpad-fix.sh). Installs `/etc/libinput/local-overrides.quirks`, ensures `libinput-tools` is installed, applies GNOME `gsettings`, and prints active quirks.)*

2. **Reload GNOME Shell / Mutter:**
   **Log out and log back in** (or reboot). `libinput` quirks are read at compositor startup.

3. **Verify active quirks:**
   Replace `event16` / `event17` if your event numbers differ (check `/proc/bus/input/devices`):
   ```bash
   sudo libinput quirks list /dev/input/event17   # keyd virtual keyboard -> AttrKeyboardIntegration=internal
   sudo libinput quirks list /dev/input/event16   # Apple Internal Trackpad -> 160x100, 160:120, 900, 800, 190
   ```

4. **Verify Disable-While-Typing (DWT) live:**
   ```bash
   sudo libinput debug-events --show-keycodes
   ```
   Type on the keyboard while brushing the trackpad—pointer motion events from the touchpad should be suppressed during and briefly after keystrokes.

---

## 5. Tuning & Calibration Guide

If palm or thumb rejection still feels too loose or too aggressive for your hands, measure your actual contact geometry and pressure with `libinput-tools` before adjusting `/etc/libinput/local-overrides.quirks`:

* **Measure touch & palm sizes (`AttrTouchSizeRange`, `AttrPalmSizeThreshold`, `AttrThumbSizeThreshold`):**
  ```bash
  sudo libinput measure touch-size /dev/input/event16
  ```
* **Measure contact pressure (`AttrPalmPressureThreshold`):**
  ```bash
  sudo libinput measure touchpad-pressure /dev/input/event16
  ```
* **Optional: Switch to macOS-style physical click-only mode:**
  If you prefer physical clicks only (no tap-to-click at all):
  ```bash
  gsettings set org.gnome.desktop.peripherals.touchpad tap-to-click false
  ```

Remember to **log out and log back in** after any edit to `/etc/libinput/local-overrides.quirks`.

### Empirical Calibration Log (2026-12-18)

Measured directly on the live `MacBookPro16,1` (`05ac:0340`, `/dev/input/event16`) via `sudo libinput measure touch-size /dev/input/event16`:

* **Stray light brushes (8 samples):** `major` peak `68–90`, `minor` peak `46–56`
* **Normal intentional finger touches (10 samples):** `major` peak `326–560`, `minor` peak `662–740`
* **Overt palm contacts (3 samples):** `major` peak `960–1068`, `minor` peak `552–692`

**Why `AttrTouchSizeRange` was changed from `20:10` to `160:120`:**
* The `20:10` range inherited from Magic Trackpad v2 (`05AC:0265`) effectively disabled light-touch filtering on this `05ac:0340` sensor, allowing all `68–90` stray brushes to register as active touches and producing `Touch jump detected and discarded` warnings in `journalctl`.
* Raising `AttrTouchSizeRange=160:120` places the touch-down floor (~`1.8×` above the `90` stray-brush ceiling and less than half of the `326` intentional minimum) cleanly between noise and intentional contact, with a 40-unit hysteresis release (`120`) to prevent light glides from dropping or chattering.
* `AttrPalmSizeThreshold=900` and `AttrThumbSizeThreshold=800` remain ideal (intentional `minor` peaked at `740`, while overt palms measured `960–1068`).

---

## 6. Quirks & Gotchas

* **Logout / reboot required:** Simply saving `/etc/libinput/local-overrides.quirks` does **not** update a running GNOME Wayland session; `libinput quirks list` will reflect the file immediately, while Mutter only picks it up on a fresh login.
* **`keyd` device interaction:** If `keyd` is disabled or replaced by another remapper in the future, verify the virtual device's exact `Name` in `/proc/bus/input/devices` and update `MatchName=` accordingly.
* **Do not remove `pmfix/` USB PM rules:** The trackpad and keyboard share USB `05ac:0340` on `t2bce_vhci`. Keep `/etc/tlp.d/01-t2.conf` and `/etc/udev/rules.d/90-apple-t2-usb-pm.rules` intact to prevent `BUG: scheduling while atomic` deadlocks.

---

## 7. Rollback

To remove `/etc/libinput/local-overrides.quirks` and print GNOME reset commands:
```bash
sudo ./fix-t2-touchpad.sh --revert
```

To also reset the modified GNOME touchpad `gsettings` keys (`tap-and-drag`, `tap-and-drag-lock`, `click-method`) automatically:
```bash
sudo ./fix-t2-touchpad.sh --revert --reset-gnome
```

Manual rollback commands:
```bash
sudo rm -f /etc/libinput/local-overrides.quirks
gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag
gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag-lock
gsettings reset org.gnome.desktop.peripherals.touchpad click-method
```
Log out and log back in after reverting so GNOME Shell / Mutter drops the quirks.
