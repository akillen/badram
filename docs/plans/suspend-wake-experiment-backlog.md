# Suspend & Wake Experimentation Backlog (`MacBookPro16,1`)

> **Status:** Deferred / Ready to Resume (`2026-12-11` baseline)  
> **Scope:** Controlled root-cause experiments for ACPI S3 (`deep`) vs. `s2idle` suspend/wake failures on the 2019 16-inch Apple MacBook Pro (`MacBookPro16,1`), plus safe fallback hardening if suspend is permanently retired.  
> **Primary Reference:** [`pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](../../pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md)

---

## 1. Status & Current Baseline (as of `2026-11-30` / `2026-12-11`)

The laptop is currently running in a **stable non-suspending daily configuration** (Solution 2 triggers disarmed) while leaving manual/controlled suspend paths open for future experimentation:

* **Hardware & OS:** `MacBookPro16,1` (Core i9-9880H, Intel UHD 630 `00:02.0` + AMD Navi 14 `0000:03:00.0`, Apple T2 `iBridge: 24.16.6005.0.0,0`), Ubuntu 26.04 LTS (`resolute`), kernel **`7.3.4-3-t2-resolute`** pinned via `apt-mark hold linux-t2` (see [`kernel-updates.md`](../../kernel-updates.md) and [`README.md`](../../README.md)).
* **Kernel & Systemd Sleep Mode (Solution 1 still active):**
  * `/sys/power/mem_sleep` reads `[s2idle] deep`.
  * `/etc/default/grub` contains `mem_sleep_default=s2idle` (and preserves all 5 BadRAM `memmap=48M\$0x...` escapes, `GRUB_BADRAM`, `GRUB_TIMEOUT=5`, `GRUB_TIMEOUT_STYLE=menu`, and `GRUB_FONT=/boot/grub/fonts/unicode-28.pf2`; backup at `/etc/default/grub.bak.20261123_224755`).
  * `/etc/systemd/sleep.conf.d/10-s2idle.conf` sets `[Sleep]` -> `MemorySleepMode=s2idle`.
* **Automatic Suspend Triggers Disarmed (Solution 2 active):**
  * `/etc/systemd/logind.conf.d/lid-lock.conf` (managed by [`pmfix/apply-lid-lock.sh`](../../pmfix/apply-lid-lock.sh)) enforces:
    * `HandleLidSwitch=lock`
    * `HandleLidSwitchExternalPower=lock`
    * `HandleLidSwitchDocked=ignore`
  * User GNOME `gsettings` (`org.gnome.settings-daemon.plugins.power`):
    * `sleep-inactive-battery-type='nothing'`
    * `sleep-inactive-battery-timeout=0`
    * `sleep-inactive-ac-type='nothing'`
* **Intentionally Permitted Paths (`AllowSuspend=no` deferred):**
  * `sudo systemctl suspend` remains usable for controlled testing without reverting a global systemd block.
  * Unattended **GDM greeter idle** (if logged out on battery) and **hardware Sleep Button (`event2`)** are still technically permitted.
  * `/etc/UPower/UPower.conf` currently sets `CriticalPowerAction=HybridSleep` (relevant if unattended battery drains to critical, or if `AllowSuspend=no` is enabled later in Track C).

---

## 2. Verified Technical Findings (Why Both Sleep Modes Currently Fail)

| Sleep Mode | What Works | Deterministic / Observed Failure | Root Cause Summary |
| :--- | :--- | :--- | :--- |
| **ACPI S3 (`deep`)** | `amdgpu` runs `MODE1 reset` on suspend and resumes SMU cleanly (`2026-11-23` x2, `2026-11-24` x2); Titan Ridge Thunderbolt xHCI (`0000:09:00.0`, `0000:7f:00.0`) recovers via `USBSTS 0x401, Reinit`. | Intermittent pre-wake hard deadlocks terminating silently on `kernel: PM: suspend entry (deep)` (`Nov 10`, `Nov 11`, `Nov 12`, `Nov 15`, `Nov 23`), even with `pm_async=off`. | Platform/PCIe/T2 link renegotiation deadlock during S3 entry/wake; `pcie-aspm-tune.service` (`powertop --auto-tune` + ASPM writes) alters PCIe `LnkCtl` ASPM and `power/control=auto` across unguarded Thunderbolt/root-port bridges. |
| **`s2idle` (Modern Standby)** | Eliminates silent S3 pre-wake deadlock (`PM: suspend entry (s2idle)` never hangs before wake). | **4/4 deterministic wake failures** (`Nov 24` x2, `Nov 29`, `Nov 30`): `amdgpu 0000:03:00.0` SMU resume `-62` + Thunderbolt xHCI `-19` (`-ENODEV`), followed by ring timeouts, `MODE1 reset` VRAM loss, `gnome-shell` `SIGABRT`, and dark Retina panel on GDM fallback (`card1` has no outputs). | 1. `amdgpu.ko` (`7.3.4-3-t2-resolute`) `amdgpu_pmops_suspend_noirq` -> `amdgpu_acpi_should_gpu_reset()` checks `pm_suspend_target_state != PM_SUSPEND_TO_IDLE`, skipping `MODE1 reset` during `s2idle`.<br>2. Firmware advertises `ACPI: PM: (supports S0 S3 S4 S5)` only (no `LPS0`/`S0ix`, no `_PR*` power resources on bridges, `amdgpu` `Runtime PM not available`).<br>3. `pcie-aspm-tune.sh` leaves Thunderbolt bridges/controllers unguarded in `L0s+L1`/`L1` + `D3hot`. |

### Exact `pcie-aspm-tune.sh` & Suspend-Guard Coverage Gap

Verified in [`pmfix/pcie-aspm-tune.sh`](../../pmfix/pcie-aspm-tune.sh):
* `build_protected_device_map()` (lines 277–301) calls `protect_device_chain()` only for vendor IDs `0x106b` (Apple/T2) and `0x1002` (AMD dGPU). Those devices are placed in `PROTECTED_DEVICES` and receive `power/control="on"` in `restore_apple_t2_runtime_pm()` (lines 663–685).
* `enable_supported_aspm()` (lines 438–515) and `run_powertop_auto_tune()` (lines 687–700) force `L0s+L1`/`L1` ASPM (`setpci ... CAP_EXP+10.w`) and leave `power/control=auto` (`D3hot`) across **all 14 Intel Titan Ridge Thunderbolt functions** (`00:01.1`, `00:01.2`, `06..09`, `7c..7f`, vendor `0x8086`).
* `build_recovery_device_list()` (lines 303–316) only matches `device_is_broadcom_wireless_or_bt()` (`0x14e4` Wi-Fi/BT), so `/usr/local/sbin/pcie-aspm-suspend-guard.sh` (invoked by `/usr/lib/systemd/system-sleep/pcie-aspm-suspend-hook` and `/etc/systemd/system/pcie-aspm-resume-restore.service`) **only guards Broadcom Wi-Fi (`05:00.0`, `00:1c.0`)** before suspend and on resume.
* Additionally, on `2026-11-24`, `pcie-aspm-tune.service` was caught mid-run by suspend and `powertop --time=10 --html=...` segfaulted (`signal 11` in `libc.so.6`, `/var/crash/_usr_sbin_powertop.0.crash`) immediately after `s2idle` wake.

---

## 3. Target Experimentation & Decision Lifecycle

```mermaid
flowchart TD
    Base["Baseline: mem_sleep=s2idle, lid-lock + gsettings active, AllowSuspend permitted"] --> Pre["Pre-Experiment Safety Check (BadRAM + GRUB 5s menu + clean workspace)"]
    Pre --> TrackA["Track A (Primary): Runtime switch to S3 deep + stop pcie-aspm-tune.service"]
    TrackA --> TestA{"Short & >15 min S3 cycles clean?"}
    TestA -- "Yes (0 deadlocks)" --> Guard["Extend PROTECTED_DEVICES & suspend-guard to Titan Ridge 0x8086 chains; re-test S3"]
    TestA -- "Display hang on wake" --> GuC["Test i915.enable_guc=3 (Solution 3) with S3"]
    GuC --> TestA
    TestA -- "S3 deadlocks persist" --> TrackB["Track B (Secondary): Evaluate newer linux-t2 kernel (s2idle / amdgpu reset / TB)"]
    Guard --> Promo{"Multi-cycle S3 pass?"}
    Promo -- "Yes" --> RollbackS12["Promote S3: roll back Solution 1 (s2idle) & Solution 2 (lid-lock + gsettings)"]
    Promo -- "No" --> TrackB
    TrackB --> TestB{"New kernel fixes s2idle or S3?"}
    TestB -- "Yes" --> Promo
    TestB -- "No / Giving up on suspend" --> TrackC["Track C (Fallback): Global hardening (AllowSuspend=no + CriticalPowerAction=PowerOff)"]
```

---

## 4. Safe Pre-Experiment Checklist

Before running any suspend test:

- [ ] **Save & close work:** Close editors/browsers with unsaved state in case a hard power-button reset is required.
- [ ] **Verify BadRAM & GRUB recovery safeguards remain intact** (never clobber `memmap` or the 5-second GRUB menu):
  ```bash
  grep -E 'GRUB_CMDLINE_LINUX_DEFAULT|GRUB_BADRAM|GRUB_TIMEOUT' /etc/default/grub
  cat /proc/cmdline
  cat /sys/power/mem_sleep
  ```
  Confirm `/proc/cmdline` shows all 5 `memmap=48M$0x...` regions (`0x1c8000000`, `0x31d000000`, `0x345000000`, `0x3c4000000`, `0x408000000`) and `/etc/default/grub` keeps `GRUB_TIMEOUT=5`, `GRUB_TIMEOUT_STYLE=menu`, and `GRUB_FONT=/boot/grub/fonts/unicode-28.pf2`.
- [ ] **Confirm live service & kernel state:**
  ```bash
  uname -r
  apt-mark showhold
  systemctl status pcie-aspm-tune.service --no-pager
  ```
- [ ] **Know post-failure triage commands** (if a test hard-locks and requires holding the power button):
  ```bash
  # Inspect the previous failed boot's sleep/wake boundary
  journalctl -b -1 | grep -iE "PM: suspend|ACPI: PM|systemd-sleep|amdgpu|xhci|smu|pcie-aspm"
  journalctl -b -1 -n 60 --no-pager
  # Check if current boot ran fsck / journal rotation due to unclean shutdown
  journalctl -b 0 -u systemd-journald | grep -iE "clean|corrupt|unclean"
  ```

---

## 5. Prioritized Experiment & Implementation Checklist

### Track A (Primary) — Test S3 `deep` Without PCIe/Thunderbolt ASPM & Runtime PM Interference

**Hypothesis:** `MacBookPro16,1` S3 `deep` already handles `amdgpu` `MODE1 reset` and Titan Ridge xHCI `Reinit` when left alone, and the intermittent `PM: suspend entry (deep)` deadlocks are triggered or compounded by `pcie-aspm-tune.service` forcing `L0s+L1`/`L1` ASPM and `power/control=auto` across the 14 unguarded Intel Titan Ridge Thunderbolt PCIe functions.

- [ ] **Step A1 — Baseline PCIe `power/control` and `LnkCtl` ASPM before disabling tuning:**
  ```bash
  for dev in 0000:00:01.1 0000:00:01.2 0000:00:1c.0 0000:05:00.0 \
             0000:06:00.0 0000:07:00.0 0000:07:01.0 0000:07:02.0 0000:07:04.0 \
             0000:08:00.0 0000:09:00.0 \
             0000:7c:00.0 0000:7d:00.0 0000:7d:01.0 0000:7d:02.0 0000:7d:04.0 \
             0000:7e:00.0 0000:7f:00.0; do
    if [[ -e "/sys/bus/pci/devices/${dev}" ]]; then
      printf '%-14s vendor=%s ctrl=%s LnkCtl=%s\n' \
        "$dev" \
        "$(cat "/sys/bus/pci/devices/${dev}/vendor" 2>/dev/null)" \
        "$(cat "/sys/bus/pci/devices/${dev}/power/control" 2>/dev/null)" \
        "$(sudo setpci -s "$dev" CAP_EXP+10.w 2>/dev/null || echo n/a)"
    fi
  done
  ```
- [ ] **Step A2 — Switch runtime sleep mode to `deep` and disable `pcie-aspm-tune.service` for a clean boot test:**
  * Temporary (current boot) runtime test:
    ```bash
    echo deep | sudo tee /sys/power/mem_sleep
    sudo systemctl stop pcie-aspm-tune.service
    ```
  * **Recommended clean-boot isolation** (because `pcie-aspm-tune.service` already wrote `LnkCtl` ASPM bits and ran `powertop --auto-tune` at boot, stopping the oneshot service does *not* undo boot-time `setpci`/`power/control` writes):
    ```bash
    sudo systemctl disable pcie-aspm-tune.service
    sudo reboot
    ```
    After reboot, set runtime `deep` (since GRUB still has `mem_sleep_default=s2idle` during testing) and re-run the Step A1 loop to confirm un-tuned `ctrl` and `LnkCtl` values:
    ```bash
    echo deep | sudo tee /sys/power/mem_sleep
    cat /sys/power/mem_sleep   # expect: s2idle [deep]
    ```
- [ ] **Step A3 — Run controlled `sudo systemctl suspend` trials (short & >15-minute durations):**
  1. Test 2–3 short cycles (~30–60 seconds) via `sudo systemctl suspend`.
  2. Test 2–3 longer cycles (>15 minutes, matching historical failure windows) on both AC and battery.
  3. After each wake, verify clean resume logs (and confirm `amdgpu` + `xhci_hcd` + Wi-Fi/BT + T2 input work):
     ```bash
     journalctl -b 0 | grep -iE "PM: suspend|ACPI: PM|amdgpu|xhci|USBSTS" | tail -n 30
     ```
- [ ] **Step A4 — If S3 succeeds without `pcie-aspm-tune.service`, narrow the fix in [`pmfix/pcie-aspm-tune.sh`](../../pmfix/pcie-aspm-tune.sh):**
  * Update `build_protected_device_map()` to also call `protect_device_chain()` for Intel Titan Ridge Thunderbolt chains (`00:01.1`, `00:01.2`, `06..09`, `7c..7f`, vendor `0x8086`), or extend `build_recovery_device_list()` / `pcie-aspm-suspend-guard.sh` so Thunderbolt root ports, switches, and xHCI endpoints have ASPM disabled and `power/control="on"` across suspend/resume.
  * Re-enable `pcie-aspm-tune.service`, reboot, switch runtime `/sys/power/mem_sleep` to `deep`, and repeat Step A3 short + >15-minute trials.
- [ ] **Step A5 (Conditional) — Test `i915.enable_guc=3` (Solution 3) if display hangs occur on S3 wake:**
  * Add `i915.enable_guc=3` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub` (preserving all 5 BadRAM `memmap` tokens and GRUB menu settings), run `sudo update-grub`, reboot, and re-test S3 `deep`.
- [ ] **Step A6 — Promotion Criteria & Rollback of Solution 1 + Solution 2 (ONLY after >=4 consecutive clean short + >15-min S3 wakes):**
  1. Roll back Solution 1 (`s2idle`) per [`pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](../../pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md#L159-L173):
     ```bash
     echo deep | sudo tee /sys/power/mem_sleep
     sudo rm -f /etc/systemd/sleep.conf.d/10-s2idle.conf
     ```
     Edit `/etc/default/grub` (or diff against `/etc/default/grub.bak.20261123_224755`) to remove **only** `mem_sleep_default=s2idle` while keeping all 5 `memmap=48M\$0x...` parameters, `GRUB_BADRAM`, `GRUB_TIMEOUT=5`, `GRUB_TIMEOUT_STYLE=menu`, and `GRUB_FONT`, then run:
     ```bash
     sudo update-grub
     ```
  2. Roll back Solution 2 (disarmed lid/idle triggers) per [`pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](../../pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md#L214-L222):
     ```bash
     sudo bash /home/aaronkillen/Development/badram/pmfix/apply-lid-lock.sh --revert
     gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type 'suspend'
     gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-timeout 900
     ```
  3. Update [`pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md`](../../pmfix/T2-MacBookPro16,1-Suspend-Wake-Freeze-Analysis.md) and [`README.md`](../../README.md) with all test results.

---

### Track B (Secondary) — Kernel Upgrade & `s2idle` Re-evaluation

If Track A still hits S3 `deep` deadlocks, re-evaluate when a newer `linux-t2` kernel is available (currently held at `7.3.4-3-t2-resolute` via `apt-mark hold linux-t2`; see [`kernel-updates.md`](../../kernel-updates.md)):

- [ ] **Step B1 — Check upstream `linux-t2` / `amdgpu` / `thunderbolt` release notes before upgrading:**
  * Look specifically for changes to `amdgpu_acpi_should_gpu_reset()` / `PM_SUSPEND_TO_IDLE`, Navi 14 SMU `s2idle` reset behavior, `amdgpu.reset_method`, or T2/Titan Ridge ACPI/Thunderbolt power-management quirks.
- [ ] **Step B2 — Perform a controlled manual kernel upgrade (keeping the previous working kernel in GRUB):**
  ```bash
  sudo apt-mark unhold linux-t2
  sudo apt update
  sudo apt install --only-upgrade linux-t2
  sudo apt-mark hold linux-t2
  ```
- [ ] **Step B3 — Re-test `s2idle` (and `deep`) in isolation with `pcie-aspm-tune.service` stopped/disabled:**
  * Verify `cat /sys/power/mem_sleep` and `uname -r`.
  * Test `sudo systemctl suspend` on both `s2idle` and `deep`, checking `journalctl -b 0` for `amdgpu` SMU `-62` and Thunderbolt xHCI `-19` errors.
  * If the new kernel breaks boot or graphics, roll back via GRUB's 5-second menu -> **Advanced options for Ubuntu** -> `7.3.4-3-t2-resolute` (see [`kernel-updates.md`](../../kernel-updates.md#L96-L110)).

---

### Track C (Fallback) — Global Hardening If Giving Up on Suspend

Use this track if both S3 `deep` and `s2idle` remain unreliable and you want zero chance of accidental suspend (including **GDM greeter battery idle**, **hardware Sleep Button `event2`**, `sudo systemctl suspend`, or future GNOME settings resets).

- [ ] **Step C1 — Understand Tradeoffs & Critical-Battery Interaction:**
  * **Pros:** Blocks all suspend paths system-wide (GDM greeter idle, Sleep Button `event2`, stray scripts/apps, and GNOME default resets).
  * **Cons:** `sudo systemctl suspend` will refuse to run until reverted. Additionally, `AllowSuspend=no` in `systemd-sleep.conf` implies `AllowHybridSleep=no`, so `/etc/UPower/UPower.conf` (`CriticalPowerAction=HybridSleep`) must be changed to `PowerOff` to ensure clean shutdown at critical battery instead of failing to hybrid-sleep.
- [ ] **Step C2 — Install systemd sleep block and update UPower critical battery action:**
  1. Create `/etc/systemd/sleep.conf.d/20-disable-suspend.conf`:
     ```ini
     [Sleep]
     AllowSuspend=no
     AllowHibernation=no
     AllowSuspendThenHibernate=no
     AllowHybridSleep=no
     ```
  2. Back up `/etc/UPower/UPower.conf` and change `CriticalPowerAction=HybridSleep` to:
     ```ini
     CriticalPowerAction=PowerOff
     ```
  3. Restart `upower.service` and verify systemd sleep configuration:
     ```bash
     sudo systemctl restart upower.service
     systemd-analyze cat-config systemd/sleep.conf
     ```
- [ ] **Step C3 — Rollback (if resuming Track A/B experiments later):**
  ```bash
  sudo rm -f /etc/systemd/sleep.conf.d/20-disable-suspend.conf
  # Restore CriticalPowerAction=HybridSleep in /etc/UPower/UPower.conf if desired, then:
  sudo systemctl restart upower.service
  ```
