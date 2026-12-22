# Apple T2 Linux Setup, Repair & Tuning Repository

This repository maintains the scripts, documentation, and operational logs for running Linux on a 2019 16-inch MacBook Pro (`MacBookPro16,1`) with hardware memory defects.

---

## Hardware Specifications

* **Machine:** Apple MacBook Pro 16-inch (2019, `MacBookPro16,1`, Board ID `Mac-E1008331FDC96864`)
* **CPU:** Intel Core i9-9880H @ 2.30 GHz (8 cores / 16 threads)
* **Security & Bridge Chip:** Apple T2 (`iBridge: 24.16.6005.0.0,0`, EFI `2103.160.2.0.0`)
* **RAM:** 16 GB DDR4-2666 MT/s (soldered, defective in upper physical addresses)
* **OS / Kernel:** Ubuntu 26.04 LTS, T2 Linux Kernel (`7.3.4-3-t2-resolute`, pinned via `apt-mark hold linux-t2`)

---

## Directory & Fix Index

### 1. [`ramfix/`](ramfix/) — Bad RAM Physical Address Quarantine
* **Documentation:** [`ramfix/T2-MacBook-Pro-BadRAM-Handover.md`](ramfix/T2-MacBook-Pro-BadRAM-Handover.md)
* **Setup Script:** [`ramfix/apply-t2-badram.sh`](ramfix/apply-t2-badram.sh)
* **Summary:**
  * Contains the physical memory fault map extracted from 8 full passes (~7 hours) of MemTest86 V11.7.
  * 100% of errors occur across 20 physical 4 KB pages in the upper address space (paired symmetrically across bit 25 / 32 MB bank mirrors). The lower 7.13 GB is 100% clean.
  * Quarantined via GRUB configuration using 5 consolidated 48 MB kernel reservations (`memmap=48M$0x1c8000000`, `memmap=48M$0x31d000000`, `memmap=48M$0x345000000`, `memmap=48M$0x3c4000000`, `memmap=48M$0x408000000`) and `GRUB_BADRAM`.

### 2. [`pmfix/`](pmfix/) — Input Freeze, Suspend/Wake & T2 USB Runtime PM Fix
* **Documentation:**
  * [`pmfix/T2-MacBook-Pro-Input-Freezes-USB-PM-Handover.md`](pmfix/T2-MacBook-Pro-Input-Freezes-USB-PM-Handover.md)
  * [`pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md)
  * [`pmfix/Trackpad-Motion-Loss-Incident.md`](pmfix/Trackpad-Motion-Loss-Incident.md)
  * [`docs/plans/suspend-wake-experiment-backlog.md`](docs/plans/suspend-wake-experiment-backlog.md) — Deferred S3 (`deep`) vs. `s2idle` experimentation plan and global `AllowSuspend=no` hardening backlog.
* **Setup Scripts:**
  * [`pmfix/apply-t2-pm-fix.sh`](pmfix/apply-t2-pm-fix.sh) — Enforces `power/control="on"` on Apple T2 virtual USB devices (`05ac:*`) via TLP, udev, and `pcie-aspm-tune.sh`.
  * [`pmfix/pcie-aspm-tune.sh`](pmfix/pcie-aspm-tune.sh) — PCIe ASPM / runtime PM tuning script synced to `/usr/local/sbin/pcie-aspm-tune.sh` (protects T2 and AMD GPU devices).
  * [`pmfix/rebind-trackpad.sh`](pmfix/rebind-trackpad.sh) — Non-persistent runtime fix: unbinds/rebinds the `usbhid` interfaces of the T2 Internal Keyboard/Trackpad (`05ac:0340`) when the trackpad registers taps but not pointer motion. See [`pmfix/Trackpad-Motion-Loss-Incident.md`](pmfix/Trackpad-Motion-Loss-Incident.md).
  * [`pmfix/apply-s2idle.sh`](pmfix/apply-s2idle.sh) — Switches sleep mode from ACPI S3 (`deep`) to `s2idle` across `/sys/power/mem_sleep`, `/etc/systemd/sleep.conf.d/10-s2idle.conf`, and `/etc/default/grub` while preserving BadRAM `memmap` escapes and high-DPI GRUB settings.
  * [`pmfix/apply-lid-lock.sh`](pmfix/apply-lid-lock.sh) — Configures `/etc/systemd/logind.conf.d/lid-lock.conf` (`HandleLidSwitch=lock`, `HandleLidSwitchExternalPower=lock`, `HandleLidSwitchDocked=ignore`) and reloads `systemd-logind` non-disruptively (`Type=notify-reload`), with `--revert` rollback and `--test-dir` dry-run support.
* **Summary:**
  * Addresses intermittent keyboard, trackpad, and Touch Bar unresponsiveness while system power buttons and OS remain alive.
  * Root cause was aggressive USB autosuspend (`control=auto`, 2000 ms timeout) triggered by TLP and `powertop --auto-tune` against Apple T2 virtual USB devices (`05ac:*` on Bus 007).
  * Suspended devices triggered fatal `BUG: scheduling while atomic` kernel errors in `irq/98-bce_dma` when waking from interrupt spinlock context, as well as `pm_runtime_work` self-deadlocks.
  * Enforces `power/control="on"` and `autosuspend_delay_ms="-1"` via `/etc/tlp.d/01-t2.conf`, `/etc/udev/rules.d/90-apple-t2-usb-pm.rules`, and updates to `pcie-aspm-tune.sh`.

### 3. [`audiofix/`](audiofix/) — 6-Channel Speaker DSP Crossover & Mic Beamforming
* **Documentation:** [`audiofix/Audio-DSP-Handover.md`](audiofix/Audio-DSP-Handover.md)
* **Setup Script:** [`audiofix/apply-audio-fix.sh`](audiofix/apply-audio-fix.sh)
* **Revert Script:** [`audiofix/revert-audio-fix.sh`](audiofix/revert-audio-fix.sh)
* **Bluetooth Headset Helper:** [`audiofix/bt-headset-mode`](audiofix/bt-headset-mode) — switch a Bluetooth headset (default WH-1000XM4) between call/mic and A2DP profiles; see the "Bluetooth headset has no mic" section of `Audio-DSP-Handover.md`.
* **Summary:**
  * Addresses tinny speaker sound, lack of bass, and microphone capture degradation on the 16" MacBook Pro's 6-transducer acoustic array (2 tweeters, 4 force-cancelling woofers, 3 mics).
  * Replaces raw un-equalized multi-channel output with the official T2 Linux `t2-apple-audio-dsp` PipeWire / WirePlumber filter chain.
  * Injects model-specific FIR impulse response curves (`tweeters-48k.wav`, `woofers-48k.wav`), psychoacoustic virtual bass (`bankstown-lv2`), loudness compensation, woofer peak limiting (`lsp-plugins-lv2`), and 3-mic beamforming (`triforce-lv2`).
  * Presents a clean, standard 2-channel stereo sink `MacBook Pro T2 DSP Speakers` (`["FL", "FR"]`) while protecting physical transducers. Fully reversible at any time via `revert-audio-fix.sh`.

### 4. [`graphics fix.md`](graphics%20fix.md) — Hybrid Graphics, PCIe Power Management & GRUB Safety
* **Documentation:** [`graphics fix.md`](graphics%20fix.md)
* **Backlog:** [`docs/plans/usbc-hpd-automation-backlog.md`](docs/plans/usbc-hpd-automation-backlog.md) — Deferred single-cable USB-C DP+PD checklist and optional udev/systemd HPD automation.
* **Setup Script:** [`fix-graphics-and-grub.sh`](fix-graphics-and-grub.sh)
* **Summary:**
  * Addresses login loops caused by `powertop --auto-tune` / ASPM autosuspending the active AMD Navi 14 dGPU.
  * Protects AMD PCIe bridges and restores GRUB 5-second countdown menu with high-DPI 28pt font for easy boot interception.
  * Eliminates periodic 3.34s video stuttering when using an external monitor + USB-C power by short-circuiting spurious `amdgpu` HPD IRQ / EDID timeouts via `amdgpu_dm_disable_hpd` and `/usr/local/sbin/t2-dp-ports`, disabling `drm_kms_helper` periodic polling (`poll=0` in `/etc/modprobe.d/drm-kms-helper-poll.conf`) and phantom `card1` connectors, and switching AMD DPM from `low` to `auto` in `/etc/udev/rules.d/30-amdgpu-pm.rules`.

### 5. [`kernel-updates.md`](kernel-updates.md) — T2 Linux Kernel Updates, DKMS & Package Pinning
* **Documentation:** [`kernel-updates.md`](kernel-updates.md)
* **Summary:**
  * Documents the resolution of the Nov 16, 2026 updater crash caused by an orphaned `snd_hda_macbookpro` DKMS module trying to build against `linux-t2` 7.3.4-3.
  * Details how the kernel metapackage `linux-t2` is pinned via `apt-mark hold` to keep kernel updates manual and predictable while allowing general system updates.
  * Includes operational cheat sheets for inspecting holds, manual upgrades, unholding, and emergency GRUB rollback.

### 6. [`keyfix/`](keyfix/) — Mac-like Keyboard Mappings (keyd)
* **Documentation:** [`keyfix/keyd-mac-keys.md`](keyfix/keyd-mac-keys.md); config copy [`keyfix/default.conf`](keyfix/default.conf) (live: `/etc/keyd/default.conf`).
* **Summary:** Swaps Ctrl/Cmd and adds Mac-style cursor, tab and app-switch bindings. Ubuntu installs the binary as `keyd.rvaiya`, not `keyd`.

### 7. [`touchpadfix/`](touchpadfix/) — Trackpad Palm Rejection, Tap Tuning & keyd DWT Fix
* **Documentation:** [`touchpadfix/Touchpad-Tuning-Handover.md`](touchpadfix/Touchpad-Tuning-Handover.md)
* **Quirks File:** [`touchpadfix/local-overrides.quirks`](touchpadfix/local-overrides.quirks) (live: `/etc/libinput/local-overrides.quirks`)
* **Setup/Revert Script:** [`touchpadfix/apply-touchpad-fix.sh`](touchpadfix/apply-touchpad-fix.sh)
* **Summary:** Restores Disable-While-Typing (DWT) broken by `keyd`'s virtual keyboard (`AttrKeyboardIntegration=internal`), overrides legacy `[Apple Touchpads USB]` quirks with Force Touch (`05ac:0340` / `hid_magicmouse`) palm/thumb/touch-size thresholds, and configures GNOME touchpad settings (`tap-to-click=true`, `tap-and-drag=false`, `click-method='fingers'`).

### 8. [`fanfix/`](fanfix/) — Thermal & Fan Control (`macsmc_hwmon`)
* **Documentation:** [`fanfix/T2-MacBook-Pro-Thermal-Fan-Handover.md`](fanfix/T2-MacBook-Pro-Thermal-Fan-Handover.md)
* **Setup Script:** [`fanfix/apply-fan-fix.sh`](fanfix/apply-fan-fix.sh) (top-level runner: [`fix-t2-fans.sh`](fix-t2-fans.sh))
* **Revert Script:** [`fanfix/revert-fan-fix.sh`](fanfix/revert-fan-fix.sh)
* **Daemon, CLI & Config:** [`fanfix/t2-fan-control.py`](fanfix/t2-fan-control.py) (live: `/usr/local/sbin/t2-fan-control`), [`fanfix/t2-fan`](fanfix/t2-fan) (live: `/usr/local/bin/t2-fan`), [`fanfix/t2-fan-control.conf`](fanfix/t2-fan-control.conf) (live: `/etc/t2-fan-control.conf`), [`fanfix/t2-fan-control.service`](fanfix/t2-fan-control.service) (live: `/etc/systemd/system/t2-fan-control.service`)
* **Summary:**
  * Replaces legacy `applesmc` fan daemons (`mbpfan`, `t2fanrd`—incompatible with `7.3.4-3-t2-resolute`'s `macsmc_hwmon`) with a `macsmc_hwmon`-native daemon (`options macsmc_hwmon fan_control=1` in `/etc/modprobe.d/macsmc-fan.conf`).
  * Compensates for the `~17–19 W` AMD Navi 14 idle thermal load (Retina `mclk` floor when external USB-C display support keeps the dGPU active) using dual die (`TCXC`/`TGDD`) + skin (`Ts0S`/`Ts1S`) curves (`balanced`, `cool`, `quiet`, `auto`), EMA smoothing, asymmetric ramp limits, and safe SMC auto-release on stop.

### 9. Utility Scripts
* **[`battery-limit`](battery-limit)** — Script to detect and configure charge stop thresholds under `/sys/class/power_supply/`.
* **[`fix-t2-usb-pm.sh`](fix-t2-usb-pm.sh)** — Top-level runner for `pmfix/apply-t2-pm-fix.sh`.
* **[`fix-t2-audio.sh`](fix-t2-audio.sh)** — Top-level runner for `audiofix/apply-audio-fix.sh`.
* **[`fix-graphics-and-grub.sh`](fix-graphics-and-grub.sh)** — Top-level runner for fixing GRUB timeout/font and protecting AMD dGPU from ASPM/powertop crashes.
* **[`fix-t2-touchpad.sh`](fix-t2-touchpad.sh)** — Top-level runner for `touchpadfix/apply-touchpad-fix.sh`.
* **[`fix-t2-fans.sh`](fix-t2-fans.sh)** — Top-level runner for `fanfix/apply-fan-fix.sh`.
