# Backlog: Automatic USB-C DisplayPort HPD Reset & Storm Suppression

**Status:** Deferred / Backlog (Nov 16, 2026)  
**Context:** A single USB-C cable (supporting both DisplayPort Alt Mode video and USB-PD power) is on order. If single-cable operation works reliably with the external monitor, the separate USB-C charging port (`card2-DP-6`) will no longer be used alongside the monitor, which may make HPD storm suppression unnecessary in normal desk use.

---

## 1. What Remains Required Even With a Single-Cable Monitor

Even if the single USB-C cable eliminates the 3.34-second HPD/EDID storm, **keep** the other fixes applied by [`fix-graphics-and-grub.sh`](../../fix-graphics-and-grub.sh):
1. **AMD DPM `auto` (`/etc/udev/rules.d/30-amdgpu-pm.rules`):** Prevents `sclk` from being clamped to `200–300 MHz` and `dcefclk` to `506 MHz` while driving dual displays (`3072x1920` internal + external monitor).
2. **DRM Polling Disabled (`/etc/modprobe.d/drm-kms-helper-poll.conf` & `card1-*` `off`):** Prevents `output_poll_execute` and `i915_hpd_poll_init_work` `>10000us` workqueue CPU stalls on the 6 unused Intel iGPU phantom connectors.
3. **PCIe ASPM Protection (`pcie-aspm-tune.sh`) & GRUB 28pt Menu:** Prevents AMD dGPU wedging (`ring gfx_0.0.0 timeout`) and preserves readable boot recovery.

---

## 2. Verification Checklist When the New USB-C Cable Arrives

1. Re-enable AMD HPD interrupts and reprobe ports:
   ```bash
   sudo t2-dp-ports reset
   ```
2. Unplug the USB-C-to-HDMI adapter and the separate USB-C power cable, then connect the monitor using **only** the new USB-C cable (video + PD power on one port).
3. Verify no HPD/EDID storm occurs over 15–30 seconds:
   ```bash
   journalctl -k --since "30 seconds ago" --no-pager | grep -E "EDID err|drm.*ERROR"
   sudo timeout 10 udevadm monitor --kernel --property --subsystem-match=drm
   ```
4. **If clean (0 errors, 0 repeated `HOTPLUG=1` uevents):** No `amdgpu_dm_disable_hpd=1` or automation is needed for single-cable use. (Note: `amdgpu_dm_disable_hpd` resets to `0` automatically on reboot.)
5. **If you still use a separate USB-C charger + monitor (e.g., on the road) and want zero-touch switching:** Proceed to Section 3 below.

---

## 3. Implementation Plan (If Re-Visited Later)

### Goal
Eliminate the need to manually run `sudo t2-dp-ports reset` / `sudo t2-dp-ports quiet` when plugging or unplugging monitors or chargers.

### Hardware Trigger Inventory (Verified Nov 16, 2026)
* **USB-C-to-HDMI Adapter:** Emits `SUBSYSTEM=="usb"` (`add`/`remove`) uevents via `xhci_hcd` (e.g., `2109:0103` VLI Inc. USB 2.0 BILLBOARD) even when `amdgpu_dm_disable_hpd=1`.
* **USB-C Charger:** Emits `SUBSYSTEM=="power_supply"`, `KERNEL=="macsmc-ac"` (`change`) uevents on plug/unplug.

### Step-by-Step Implementation Checklist
1. **Create `/usr/local/sbin/t2-dp-hpd-auto`:**
   * Runs `/usr/local/sbin/t2-dp-ports reset` (`amdgpu_dm_disable_hpd=0` + `detect` on `card2-DP-*`).
   * Sleeps ~15–20 seconds so display negotiation / HDMI adapter / charger PD settling finishes.
   * Samples `journalctl -k --since "12 seconds ago" --no-pager` for `EDID err` and `timeout 5 udevadm monitor --kernel --property --subsystem-match=drm` for `HOTPLUG=1` on any `disconnected` `card2-DP-*` connector.
   * If a storm is detected, runs `/usr/local/sbin/t2-dp-ports quiet` (`amdgpu_dm_disable_hpd=1`); otherwise leaves `amdgpu_dm_disable_hpd=0`.
2. **Create systemd service `/etc/systemd/system/t2-dp-hpd-auto.service`:**
   * `Type=oneshot`, `ExecStart=/usr/local/sbin/t2-dp-hpd-auto`.
   * Note: Multiple rapid udev triggers coalesce into a single running instance in systemd (avoiding concurrent runs).
3. **Create udev rule `/etc/udev/rules.d/95-t2-dp-hpd-auto.rules`:**
   * Trigger `TAG+="systemd", ENV{SYSTEMD_WANTS}="t2-dp-hpd-auto.service"` on:
     * `SUBSYSTEM=="power_supply", KERNEL=="macsmc-ac", ACTION=="change"`
     * `SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ACTION=="add|remove"` (optionally filtered to external buses / non-T2 devices)
4. **Update [`fix-graphics-and-grub.sh`](../../fix-graphics-and-grub.sh) and [`graphics fix.md`](../../graphics%20fix.md)** with installation and rollback steps (`rm` the rule/service/script and `udevadm control --reload-rules`).
