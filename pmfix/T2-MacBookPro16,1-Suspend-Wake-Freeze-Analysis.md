# Apple T2 MacBook Pro (`MacBookPro16,1`) Suspend/Resume Lockup Analysis & Troubleshooting Runbook

This document records the incident investigation, technical root cause, journal evidence, and concrete remediation steps for the black-screen freeze / wake failure encountered on the 16" 2019 MacBook Pro (`MacBookPro16,1`) running Ubuntu T2 Linux (`ubuntu-26.04-7.3.3-2-t2-resolute`).

---

## 1. Incident Overview (2026-11-11)

* **Symptom:** The laptop was put into sleep (screen off). Upon attempting to wake the machine, the display remained black and inputs were unresponsive. Holding down the physical power button caused a cold reboot.
* **Investigation Goal:** Determine whether holding the power button forced an unnecessary reboot of a functioning system, or if the system was already hard-locked / crashed.
* **Verdict:** **The system was hard-locked in early wake / S3 sleep.** The power button force-shutdown was necessary to recover; the operating system and kernel were completely frozen and unreachable.

---

## 2. Journal & Kernel Log Evidence

### Timeline of the Crash (Boot `-1`)
Inspecting `journalctl -b -1`:

1. **Successful prior wake (20:24:33 EST):**
   Earlier in the same boot session, a wake from lid open succeeded because wake started almost immediately upon sleep entry:
   ```text
   Nov 11 20:24:33 badram systemd-logind[2285]: Lid opened.
   Nov 11 20:24:33 badram kernel: ACPI: PM: Preparing to enter system sleep state S3
   Nov 11 20:24:33 badram kernel: ACPI: PM: Waking up from system sleep state S3
   Nov 11 20:24:34 badram kernel: PM: suspend exit
   Nov 11 20:24:34 badram systemd-sleep[37662]: System returned from sleep operation 'suspend'.
   ```

2. **The fatal sleep transition (20:51:28–20:51:29 EST):**
   At 20:51:28, systemd initiated normal deep sleep:
   ```text
   Nov 11 20:51:28 badram systemd[1]: Reached target sleep.target - Sleep.
   Nov 11 20:51:28 badram systemd[1]: Starting systemd-suspend.service - System Suspend...
   Nov 11 20:51:29 badram systemd-sleep[41122]: Successfully froze unit 'user.slice'.
   Nov 11 20:51:29 badram pcie-aspm-suspend-guard[41141]: Disabling ASPM on Broadcom PCIe branch before suspend.
   Nov 11 20:51:29 badram systemd-sleep[41122]: Performing sleep operation 'suspend'...
   Nov 11 20:51:29 badram kernel: PM: suspend entry (deep)
   ```
   **This was the final log entry written by boot `-1`.**

3. **Failure to execute resume:**
   * No `ACPI: PM: Waking up from system sleep state S3` was logged.
   * No `PM: suspend exit` was logged.
   * No power key, lid, keyboard, or trackpad events were recorded.
   * No `systemd-logind` power button event was triggered (a short press normally logs `Power key pressed short`).

4. **Confirmation of hard crash on subsequent boot (`boot 0` at 20:55:24 EST):**
   ```text
   Nov 11 20:55:57 badram systemd-journald[495]: File /var/log/journal/.../user-1000.journal corrupted or uncleanly shut down, renaming and replacing.
   ```
   This identical failure signature also terminated boot `-2` (`Nov 10 11:40:50 kernel: PM: suspend entry (deep)`).

### 2026-11-23 Recurrence (`7.3.4-3-t2-resolute`, `pm_async=off` active)

Subsequent journal analysis confirmed that S3 `deep` lockups continued on kernel `7.3.4-3-t2-resolute` even with `pm_async=off` active:

* **Repeated S3 Termination Signature:** Boots `-4` (`Nov 11 20:51:29`), `-3` (`Nov 12 07:36:29`), `-2` (`Nov 15 17:05:20`), and `-1` (`Nov 23 16:15:23`) all terminated on `kernel: PM: suspend entry (deep)`.
* **Intermittent Success Followed by Hard Lock (Nov 23, Boot `-1`):** Two earlier S3 cycles in boot `-1` succeeded (`08:18:18 -> 12:14:30` and `12:29:32 -> 14:13:00`), whereas the third suspend at `16:15:23` hard-locked.
* **Unclean Recovery Evidence (Nov 23, Boot `0` at `16:51:42`):** Boot `0` at `16:51:42` recorded `systemd-fsck` journal/dirty-bit recovery and `systemd-journald` rotating unclean `system.journal` and `user-1000.journal`.
* **Verified Live Sleep State (`2026-11-23` after running `pmfix/apply-s2idle.sh`):** `/sys/power/mem_sleep` is now `[s2idle] deep`, `/etc/systemd/sleep.conf.d/10-s2idle.conf` is installed (`MemorySleepMode=s2idle`), and `mem_sleep_default=s2idle` is persisted in `/etc/default/grub` (backup `/etc/default/grub.bak.20261123_224755`).

---

## 3. Technical Root Cause

### Hardware Architecture: MacBookPro16,1
* **Dual Graphics:** Intel Coffee Lake UHD 630 iGPU (`00:02.0`, `i915`) + AMD Navi 14 Radeon Pro 5300M/5500M dGPU (`03:00.0`, `amdgpu`).
* **Display Wiring:** The internal eDP Retina display panel is physically multiplexed and driven via the AMD discrete GPU framebuffer.
* **Apple T2 Bridge Chip (`iBridge: 24.16.6005.0.0,0`):** Manages internal NVMe storage, virtualized USB input devices (keyboard/trackpad/Touch Bar via `t2bce`), system management controller (SMC), and thermal/power states.

### The Failure Mechanism
1. **Lack of Native S3 Firmware Support:**
   Apple designed T2 Mac firmware specifically for macOS power nap, darkwake, and S0ix Modern Standby. It lacks validated ACPI S3 (`deep`) firmware paths.
2. **PCIe & GPU State Desynchronization on Wake:**
   When entering S3 `deep` sleep (`/sys/power/mem_sleep = [deep]`), CPU core rails and PCIe links are powered down. Upon wake, the T2 chip, the Intel CPU, and the AMD dGPU must re-establish PCIe link training and re-upload firmware to the AMD SMU/PSP engines. 
3. **Deadlock / Catastrophic Wake Hang:**
   If the AMD dGPU or T2 PCIe bus fails to renegotiate before the ACPI low-level resume handoff completes, the CPU hangs before waking non-boot CPUs or unfreezing the console. The screen stays powered off, kernel printk cannot write to disk, and the machine sits in a hard deadlock.
4. **ASPM / Runtime PM Compounding Factors:**
   The active `pcie-aspm-tune.service` (`powertop --auto-tune`) alters PCIe Link Control ASPM registers across system buses at boot. While Broadcom Wi-Fi endpoints have pre-suspend disable hooks, aggressive link power states on root ports or PCIe switches increase link retraining failure rates coming out of low-power states.

---

## 4. Remediation Strategies & Solutions

### Solution 1: Switch from S3 `deep` to `s2idle` (Recommended)

`s2idle` (Suspend-to-Idle / Modern Standby) keeps the kernel running in a shallow idle sleep state without cutting power to the CPU core or PCIe buses. The hardware does not undergo full ACPI S3 link training upon wake.

> **Status Note (`2026-11-23` — Applied Live):** `sudo bash /home/aaronkillen/Development/badram/pmfix/apply-s2idle.sh` has been executed. `/sys/power/mem_sleep` is now `[s2idle] deep`, `/etc/systemd/sleep.conf.d/10-s2idle.conf` is installed (`MemorySleepMode=s2idle`), and `mem_sleep_default=s2idle` is persisted in `/etc/default/grub` (backup `/etc/default/grub.bak.20261123_224755`).

#### Automated Setup (`pmfix/apply-s2idle.sh`)

Run the idempotent setup script with `sudo`:

```bash
sudo bash /home/aaronkillen/Development/badram/pmfix/apply-s2idle.sh
```

For a non-live dry run against a copied GRUB config (without touching `/etc/default/grub` or running `update-grub`):

```bash
bash /home/aaronkillen/Development/badram/pmfix/apply-s2idle.sh --test-grub <temp-grub-copy>
```

**What `apply-s2idle.sh` configures and verifies:**
1. Writes `s2idle` to `/sys/power/mem_sleep` for immediate runtime effect.
2. Creates `/etc/systemd/sleep.conf.d/10-s2idle.conf` with `[Sleep]` and `MemorySleepMode=s2idle`.
3. Backs up `/etc/default/grub` to `/etc/default/grub.bak.<timestamp>`.
4. Inserts `mem_sleep_default=s2idle` into `GRUB_CMDLINE_LINUX_DEFAULT` while preserving all 5 `memmap=48M\$0x...` BadRAM escapes (`0x1c8000000`, `0x31d000000`, `0x345000000`, `0x3c4000000`, `0x408000000`), `GRUB_BADRAM`, `GRUB_TIMEOUT_STYLE=menu`, `GRUB_TIMEOUT=5`, and `GRUB_FONT`.
5. Runs pre-flight safety checks on `/etc/default/grub`, executes `update-grub`, and verifies `/boot/grub/grub.cfg` contains both `mem_sleep_default=s2idle` and all 5 BadRAM `memmap` parameters.

* **Manual equivalent steps (reference):**
  * Immediate runtime test: `echo s2idle | sudo tee /sys/power/mem_sleep`
  * Persistent systemd drop-in: `/etc/systemd/sleep.conf.d/10-s2idle.conf` containing:
    ```ini
    [Sleep]
    MemorySleepMode=s2idle
    ```
  * Persistent GRUB kernel argument: add `mem_sleep_default=s2idle` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub` (preserving all `memmap=48M\$0x...` BadRAM parameters), then run `sudo update-grub`.
* **Pros/Cons:** Eliminates ACPI S3 wake deadlocks. Consumes slightly more battery during sleep (~2–4% per hour depending on idle peripherals).

#### Rollback / Reversion (Solution 1)

1. Restore live runtime sleep mode to ACPI S3 `deep`:
   ```bash
   echo deep | sudo tee /sys/power/mem_sleep
   ```
2. Remove the persistent systemd sleep drop-in:
   ```bash
   sudo rm -f /etc/systemd/sleep.conf.d/10-s2idle.conf
   ```
3. Restore `/etc/default/grub` from `/etc/default/grub.bak.<timestamp>` (or remove only `mem_sleep_default=s2idle` while keeping all BadRAM `memmap` and GRUB menu settings intact), then regenerate GRUB:
   ```bash
   sudo update-grub
   ```

---

### Solution 2: Replace Suspend with Display Blank & Lock

If maximum stability and battery preservation when unattended are required, many T2 Linux users disable system-level suspend entirely and rely on screen blanking for day-to-day use, doing a clean shutdown when packing the laptop:

1. **GNOME Power Settings:**
   * Settings $\to$ Power $\to$ **Automatic Suspend: Off**.
2. **Lid Switch Behavior (`/etc/systemd/logind.conf` or drop-in `/etc/systemd/logind.conf.d/lid-lock.conf`):**
   ```ini
   [Login]
   HandleLidSwitch=lock
   HandleLidSwitchExternalPower=lock
   ```
   Apply with: `sudo systemctl restart systemd-logind`

---

### Solution 3: Add T2 Hybrid Graphics Wake Parameter

The T2Linux hybrid graphics guidelines recommend ensuring the Intel graphics driver loads GuC firmware properly to avoid display engine hangs during wake transitions:

* Add `i915.enable_guc=3` to `GRUB_CMDLINE_LINUX_DEFAULT` in `/etc/default/grub`.
* Run `sudo update-grub`.

---

### Solution 4: Audit `pcie-aspm-tune.service` & `powertop`

If wake stability issues persist under `s2idle`:
* Test suspending with `pcie-aspm-tune.service` stopped/disabled:
  ```bash
  sudo systemctl stop pcie-aspm-tune.service
  ```
* Verify if un-tuned PCIe link states eliminate bus dropouts during wake transitions.

---

## 5. Quick Verification Commands

```bash
# Check current configured sleep states
cat /sys/power/mem_sleep

# Check journal logs for previous boot sleep/wake events
journalctl -b -1 | grep -iE "PM: suspend|ACPI: PM|systemd-sleep"

# Check if last shutdown was clean
journalctl -b 0 -u systemd-journald | grep -i "clean"
```
