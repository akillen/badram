# T2 MacBook Pro Graphics, PCIe Power Management & GRUB Safety Guide

## 1. What Actually Happened (Root Cause Investigation)

Earlier, when attempting to turn discrete graphics on (`dgpu-on`) to connect an external monitor, the system experienced a login loop (logging in via GDM would instantly freeze and kick you back to the login screen).

### Root Causes Discovered in System Logs:
1. **The Login Loop / GPU Freeze:**
   * It was **not** a fundamental Wayland incompatibility.
   * During boot, `pcie-aspm-tune.service` executed `powertop --auto-tune` and forced PCIe ASPM link power management across the system.
   * Because the AMD Navi 14 dGPU (`0000:03:00.0`, vendor ID `0x1002`) was only protected when turned off via `vgaswitcheroo`, `powertop --auto-tune` enabled runtime autosuspend and aggressive link power management on the AMD GPU and its upstream PCIe bridges while GNOME Shell was actively rendering.
   * This triggered:
     ```
     kernel: amdgpu 0000:03:00.0: ring gfx_0.0.0 timeout
     kernel: amdgpu 0000:03:00.0: [drm] device wedged
     gnome-shell: amdgpu: The CS has cancelled because the context is lost.
     ```
   * As soon as the GPU wedged, GNOME Shell crashed and logind terminated the user session, trapping you in a login loop.

2. **The GRUB Intercept Nightmare:**
   * `/etc/default/grub` had `GRUB_TIMEOUT=0` and `GRUB_TIMEOUT_STYLE=hidden`.
   * On Apple EFI firmware, this made intercepting GRUB nearly impossible without spamming Escape, which easily dumped you into an unconfigured `grub>` command prompt.
   * Furthermore, on the 16-inch Retina display (3072x1920), no high-DPI GRUB font was specified, rendering bootloader text tiny and unreadable.

---

## 2. The Solution & Safeguards

We created and maintain the automated runner script: [`fix-graphics-and-grub.sh`](fix-graphics-and-grub.sh)

### What it does:
1. **GRUB Peace of Mind:**
   * Generates a large **28pt high-DPI font** (`/boot/grub/fonts/unicode-28.pf2`) from `DejaVuSansMono.ttf`.
   * Sets `GRUB_TIMEOUT=5` and `GRUB_TIMEOUT_STYLE=menu`.
   * **Result:** Every time you boot or reboot, GRUB will comfortably show a 5-second countdown menu with big, clear, readable text. You will **never** have to mash the Escape key or panic again.
   * Preserves all `BadRAM` parameters (`GRUB_BADRAM`, `memmap=...`) intact.
2. **AMD dGPU PCIe & Power Protection:**
   * Updated `pcie-aspm-tune.sh` to explicitly add `0x1002` (AMD vendor ID) and all its upstream PCIe bridges to `PROTECTED_DEVICES`.
   * Prevents `powertop --auto-tune` or ASPM scripts from ever touching the AMD GPU power states or PCIe links while it is running.
3. **Restores `amdgpu-off.service` (Disabled):**
   * Recreates `/etc/systemd/system/amdgpu-off.service`.
   * Keeps it **disabled** so the AMD card remains powered on for external monitors.
   * Restores full functionality to the `dgpu-on`, `dgpu-off`, and `dgpu-status` aliases in `~/.bashrc`.
4. **AMD DPM Dynamic Scaling (`auto`):**
   * Updates `/etc/udev/rules.d/30-amdgpu-pm.rules` (backing up the prior rule to `/etc/30-amdgpu-pm.rules.bak`) from `"low"` to `"auto"` and applies `auto` immediately to `power_dpm_force_performance_level`.
5. **Spurious USB-C Power HPD Suppression & DRM Polling Disable:**
   * Persists `options drm_kms_helper poll=0` in `/etc/modprobe.d/drm-kms-helper-poll.conf` and sets `/sys/module/drm_kms_helper/parameters/poll` to `N`.
   * Forces disconnected Intel iGPU (`card1-*`) phantom connectors to `off`.
   * Installs `/usr/local/sbin/t2-dp-ports` (`status`, `quiet`, `reset`) and sets `/sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd` to `1` (`adev->dm.disable_hpd_irq = 1`) so `amdgpu` short-circuits HPD interrupts from the USB-C power port before locking `dc_lock` or probing EDID.

---

## 3. Nov 16, 2026 Investigation: Periodic 3.34s Video Stuttering with External USB-C Monitor & USB-C Power

### Symptoms Observed
With an external monitor connected via HDMI-over-USB-C (`card2-DP-5`, `CONNECTOR=141`, `1920x1280`) and USB-C power plugged into another port (`card2-DP-6`, `CONNECTOR=148`), desktop video paused briefly every ~3–4 seconds (~18 times per minute).

### Root Causes Discovered in Live Telemetry & Kernel Disassembly
1. **3.34-Second HPD Interrupt Storm & Kernel `dc_lock` / EDID Stall on `card2-DP-6` (`CONNECTOR=148`):**
   * `udevadm monitor --kernel --property` showed a continuous stream of `ACTION=change SUBSYSTEM=drm HOTPLUG=1 CONNECTOR=148 DEVNAME=/dev/dri/card2` uevents every **3.34 seconds** from the USB-C power port (`card2-DP-6`, `status=disconnected`).
   * Each `HOTPLUG=1` uevent triggered `systemd-udevd`, `switcheroo-control`, and synchronous `gnome-shell` (Mutter) DRM connector re-probing.
   * **Why `echo off > /sys/class/drm/card2-DP-6/status` alone was insufficient:**
     * While setting `connector->force = DRM_FORCE_OFF` stopped the userspace `HOTPLUG=1` uevent (`card2` ctime stopped updating and `switcheroo-control` went idle), `journalctl -k` showed the kernel was still emitting every 3.34 seconds:
       ```
       kernel: [drm:dm_helpers_read_local_edid [amdgpu]] *ERROR* EDID err: 2, on connector: DP-6
       kernel: amdgpu 0000:03:00.0: [drm] *ERROR* Failed to read EDID
       ```
     * Disassembly of `handle_hpd_irq_helper` (`0x428f44..0x428fda` in `amdgpu.ko`) confirmed why: because the USB-C power port pulses the physical HPD pin **HIGH**, `dc_link_detect_connection_type()` returns `dc_connection_single (1)`. When `connector->force == DRM_FORCE_OFF (2)` and `new_connection_type != 0`, `handle_hpd_irq_helper` skips the early branch, acquires the global Display Core mutex (`mutex_lock(&adev->dm.dc_lock)`), and calls `dc_link_detect()` -> `dm_helpers_read_local_edid()` on `DP-6`—blocking for ~250 ms while I2C/AUX EDID reads time out. During those ~250 ms every 3.34 seconds, `amdgpu_dm_atomic_commit_tail()` cannot commit frames to `eDP-1` or `DP-5`.
   * **Complete Kernel-Level Fix (`amdgpu_dm_disable_hpd`):**
     * Disassembly of `handle_hpd_irq_helper` (`0x428d97`) and `handle_hpd_rx_irq` (`0x4291c3`) shows the very first check at entry—before locking `handle_hpd_lock` or `adev->dm.dc_lock`—is `if (adev->dm.disable_hpd_irq) return;`.
     * Writing `1` to `/sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd` (after resetting `card2-DP-6/status` back to `detect`) causes both HPD handlers to return immediately at entry without acquiring `dc_lock` or attempting EDID reads.

2. **AMD dGPU Clamped to `low` Performance Level:**
   * `/etc/udev/rules.d/30-amdgpu-pm.rules` forced `ATTR{device/power_dpm_force_performance_level}="low"` (and `udevd` re-applied it on every 3.34s uevent).
   * This pinned `sclk` (GFXCLK) to `0–300 MHz` and capped `dcefclk` at `506 MHz` (instead of `1266 MHz`) while driving both the 3072x1920 Retina panel (`eDP-1`) and the 1920x1280 external monitor (`DP-5`).
   * Switching to `auto` lets the GPU idle at `300 MHz` / GFXOFF on a single screen while dynamically boosting clocks for dual-display compositing and video playback.

3. **Kernel Workqueue CPU Hogging (`output_poll_execute` & `i915_hpd_poll_init_work`):**
   * `journalctl -k` recorded `workqueue: i915_hpd_poll_init_work [i915] hogged CPU for >10000us 4099 times` and `workqueue: output_poll_execute hogged CPU for >10000us 4099 times`.
   * Because Apple GMUX routes all physical connectors to `card2` (`amdgpu`), `card1` (`i915`) exposes 6 unusable phantom outputs (`card1-DP-1..3`, `card1-HDMI-A-1..3`). Turning those `off` and disabling `drm_kms_helper` periodic polling (`poll=0`) prevents background polling stalls.

---

## 4. How to Apply & Manage USB-C Ports

In your terminal, execute:
```bash
sudo /home/aaronkillen/Development/badram/fix-graphics-and-grub.sh
```

Once run, you can safely plug in your external monitor and USB-C power without periodic stuttering or losing boot access.

### Managing USB-C DisplayPort Detection (`t2-dp-ports`)
Because `amdgpu_dm_disable_hpd=1` short-circuits AMD display hotplug interrupt handling to eliminate the USB-C charging port's HPD/EDID storm, use `/usr/local/sbin/t2-dp-ports` whenever you plug, unplug, or move your external monitor cable:

* **Check current connector states, DPM level, and `amdgpu_dm_disable_hpd`:**
  ```bash
  sudo t2-dp-ports status
  ```
* **Re-enable HPD interrupt handling and reprobe all `card2-DP-*` ports (when plugging/unplugging/moving a monitor):**
  ```bash
  sudo t2-dp-ports reset
  ```
* **Re-suppress HPD IRQ storms after the monitor is active:**
  ```bash
  sudo t2-dp-ports quiet
  ```

> **Backlog:** If you want `t2-dp-ports reset` / `quiet` automated via `udev` + `systemd` (or want the checklist for testing a single-cable USB-C DP+PD monitor setup), see [`docs/plans/usbc-hpd-automation-backlog.md`](docs/plans/usbc-hpd-automation-backlog.md).

---

## 5. Rollback / Reversion Commands

To revert the Nov 16, 2026 display polling, HPD suppression, and AMD DPM changes:
```bash
# 1. Re-enable amdgpu HPD interrupt handling
echo 0 | sudo tee /sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd

# 2. Restore all card1 and card2 connectors to automatic detection
for s in /sys/class/drm/card*-*/status; do echo detect | sudo tee "$s" >/dev/null; done

# 3. Re-enable drm_kms_helper periodic polling
echo Y | sudo tee /sys/module/drm_kms_helper/parameters/poll
sudo rm -f /etc/modprobe.d/drm-kms-helper-poll.conf

# 4. Restore previous 30-amdgpu-pm.rules (if backed up) and reload udev
if [ -f /etc/30-amdgpu-pm.rules.bak ]; then
    sudo cp -a /etc/30-amdgpu-pm.rules.bak /etc/udev/rules.d/30-amdgpu-pm.rules
    sudo udevadm control --reload-rules
    echo low | sudo tee /sys/class/drm/card2/device/power_dpm_force_performance_level
fi

# 5. Remove helper script (optional)
sudo rm -f /usr/local/sbin/t2-dp-ports
```
