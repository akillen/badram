# AGENTS.md — Operational Guide & Repository Context

## 1. What This Repository Is

This repository (`/home/aaronkillen/Development/badram`) is the **living history, hardware configuration, incident log, and operational runbook** for the host machine it resides on: a **2019 16-inch Apple MacBook Pro (`MacBookPro16,1`)** running Ubuntu 26.04 LTS (`resolute`) with the T2 Linux kernel (`linux-t2`).

It is **not** a standalone software product. Instead, it serves as institutional memory and infrastructure-as-code for keeping this specific machine stable across hardware quirks, defective upper-RAM pages, Apple T2 bridge chip constraints, hybrid GPU switching, and acoustic DSP routing.

---

## 2. Core Principles for Agents Working Here

1. **Always Update the Documentation:**
   * Whenever you investigate a crash, change a system setting, hold/unhold a package, or modify a script, **record it in the repository's markdown files** (and update [`README.md`](README.md) if adding a new file or capability).
   * Do not just print instructions in chat—persist the root cause, the fix, and the **reversion/rollback commands** in the docs so future sessions and the user can rely on them.

2. **Never Clobber Critical Hardware Safeguards:**
   * **BadRAM Quarantine (`ramfix/`):** This machine has physical memory defects in upper DDR4 addresses. `/etc/default/grub` contains five `memmap=48M$...` kernel parameters and a `GRUB_BADRAM` mask. **Never remove or overwrite these parameters** when editing GRUB settings.
   * **T2 USB Input Protection (`pmfix/`):** Apple T2 virtual USB devices (`05ac:*` on `t2bce` / `bce_dma`) will hard-lock or trigger `BUG: scheduling while atomic` if subjected to USB autosuspend. Never allow `tlp` or `powertop --auto-tune` to enable autosuspend on Apple USB devices.
   * **AMD dGPU Power Protection (`graphics fix.md`):** The AMD Navi 14 dGPU (`0000:03:00.0`, vendor `0x1002`) will wedge (`ring gfx_0.0.0 timeout`) and cause a GDM login loop if `powertop --auto-tune` or ASPM scripts put its PCIe link into low-power states while active.
   * **GRUB Visibility (`graphics fix.md`):** Keep `GRUB_TIMEOUT=5`, `GRUB_TIMEOUT_STYLE=menu`, and `GRUB_FONT=/boot/grub/fonts/unicode-28.pf2` intact so the user always has a readable boot menu on the Retina panel for emergency recovery.

3. **Idempotent Scripts & Clear Rollbacks:**
   * All `apply-*.sh` and `fix-*.sh` scripts should be idempotent, back up existing `/etc/...` configurations before modifying them, and have documented rollback procedures.

---

## 3. Repository Navigation Map

| Path | Subsystem | Purpose & Contents |
| :--- | :--- | :--- |
| [`README.md`](README.md) | **Master Index** | Hardware specifications and high-level directory index of all fixes and scripts. |
| [`ramfix/`](ramfix/) | **Memory Quarantine** | [`T2-MacBook-Pro-BadRAM-Handover.md`](ramfix/T2-MacBook-Pro-BadRAM-Handover.md) & [`apply-t2-badram.sh`](ramfix/apply-t2-badram.sh). Isolates 20 faulty 4 KB physical RAM pages discovered across 8 passes of MemTest86 using 5 consolidated 48 MB `memmap` kernel reservations. |
| [`pmfix/`](pmfix/) | **Power, Input & Sleep** | [`T2-MacBook-Pro-Input-Freezes-USB-PM-Handover.md`](pmfix/T2-MacBook-Pro-Input-Freezes-USB-PM-Handover.md), [`T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md), [`apply-t2-pm-fix.sh`](pmfix/apply-t2-pm-fix.sh), and [`pcie-aspm-tune.sh`](pmfix/pcie-aspm-tune.sh). Prevents trackpad/keyboard freezes and documents ACPI S3 vs. `s2idle` sleep behavior. |
| [`audiofix/`](audiofix/) | **Audio & Mic DSP** | [`Audio-DSP-Handover.md`](audiofix/Audio-DSP-Handover.md), [`apply-audio-fix.sh`](audiofix/apply-audio-fix.sh), and [`revert-audio-fix.sh`](audiofix/revert-audio-fix.sh). Configures PipeWire/WirePlumber 6-speaker crossover FIR filters, virtual bass, woofer limiters, and 3-mic beamforming. |
| [`graphics fix.md`](graphics%20fix.md) | **GPU & GRUB Menu** | Root cause analysis and documentation for [`fix-graphics-and-grub.sh`](fix-graphics-and-grub.sh). Protects the AMD dGPU from ASPM/powertop hangs and configures the 28pt high-DPI GRUB boot menu. |
| [`kernel-updates.md`](kernel-updates.md) | **Kernel Updates & Holds** | Documents the `linux-t2` metapackage hold (`apt-mark hold linux-t2`), removal of the broken `snd_hda_macbookpro` DKMS hook, manual kernel upgrade steps, and GRUB kernel rollback procedures. |
| [`keyfix/`](keyfix/) | **Mac Key Mappings** | [`keyd-mac-keys.md`](keyfix/keyd-mac-keys.md) & [`default.conf`](keyfix/default.conf). Swaps Ctrl/Cmd via `keyd` (`keyd.rvaiya`) and adds Mac-style cursor, tab, and app-switch bindings. |
| [`touchpadfix/`](touchpadfix/) | **Trackpad & DWT Tuning** | [`Touchpad-Tuning-Handover.md`](touchpadfix/Touchpad-Tuning-Handover.md), [`local-overrides.quirks`](touchpadfix/local-overrides.quirks), & [`apply-touchpad-fix.sh`](touchpadfix/apply-touchpad-fix.sh). Restores `keyd` Disable-While-Typing, sets Force Touch palm/thumb quirks (`05ac:0340`), and tunes GNOME touchpad settings. |
| [`fanfix/`](fanfix/) | **Thermal & Fan Control** | [`T2-MacBook-Pro-Thermal-Fan-Handover.md`](fanfix/T2-MacBook-Pro-Thermal-Fan-Handover.md), [`t2-fan-control.py`](fanfix/t2-fan-control.py), [`t2-fan`](fanfix/t2-fan), [`t2-fan-control.conf`](fanfix/t2-fan-control.conf), [`t2-fan-control.service`](fanfix/t2-fan-control.service), [`apply-fan-fix.sh`](fanfix/apply-fan-fix.sh), & [`revert-fan-fix.sh`](fanfix/revert-fan-fix.sh). Unlocks `macsmc_hwmon` `fan_control=1` and drives dual die+skin fan curves (`quiet`/`balanced`/`cool`/`auto`). |
| [`battery-limit`](battery-limit) | **Battery Health** | CLI utility to inspect and set battery charge stop thresholds via `/sys/class/power_supply/`. |
| `fix-*.sh` | **Top-Level Runners** | Convenience wrapper scripts at the repo root (`fix-t2-usb-pm.sh`, `fix-t2-audio.sh`, `fix-graphics-and-grub.sh`, `fix-t2-touchpad.sh`, `fix-t2-fans.sh`). |

---

## 4. Key Live System Locations Mapped to This Repo

When inspecting or comparing the live Ubuntu installation against this repository, check these system paths:

* **Bootloader & Kernel Args:** `/etc/default/grub` and `/boot/grub/grub.cfg`
* **PCIe & Power Tuning Service:** `/usr/local/sbin/pcie-aspm-tune.sh` and `/etc/systemd/system/pcie-aspm-tune.service`
* **T2 USB Power Rules:** `/etc/tlp.d/01-t2.conf` and `/etc/udev/rules.d/90-apple-t2-usb-pm.rules`
* **Discrete GPU Control:** `/etc/systemd/system/amdgpu-off.service` and `dgpu-on` / `dgpu-off` / `dgpu-status` aliases in `~/.bashrc`
* **Audio DSP Configs:** `/usr/share/pipewire/devices/apple-t2/`, `/usr/share/wireplumber/wireplumber.conf.d/99-t2-dsp.conf`, and `/etc/systemd/system/t2-audio-hardware-volume.service`
* **Touchpad & DWT Quirks:** `/etc/libinput/local-overrides.quirks` (libinput DWT & trackpad quirks)
* **Thermal & Fan Control (`macsmc_hwmon`):** `/etc/modprobe.d/macsmc-fan.conf`, `/etc/t2-fan-control.conf`, `/usr/local/sbin/t2-fan-control`, `/usr/local/bin/t2-fan`, and `/etc/systemd/system/t2-fan-control.service`
* **APT Repositories & Holds:** `/etc/apt/sources.list.d/t2.list` and `apt-mark showhold` (currently holding `linux-t2`)
