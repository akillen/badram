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

### 2026-11-24 `s2idle` Wake Failures & Apport Report (`7.3.4-3-t2-resolute`, `mem_sleep_default=s2idle`)

Testing `s2idle` across two boots eliminated the silent S3 pre-wake deadlock, but both tested `s2idle` wakes failed `amdgpu` SMU resume deterministically:

1. **Boot `-2` (`2026-11-24 01:33:54 EST`):** First `s2idle` wake failed `amdgpu 0000:03:00.0` SMU resume (`SMU: No response msg_reg: 6 resp_reg: 0`, `resume of IP block <smu> failed -62`), followed by an `amdgpu_irq_put` kernel `WARNING` (`01:34:27`) and reboot (`01:34:35`). (By contrast, two earlier S3 `deep` wakes in the same boot at `20:54:38` and `22:46:30` resumed `amdgpu` SMU cleanly.)
2. **Boot `-1` (`2026-11-24 19:18:48–19:20:40 EST`):**
   * `pcie-aspm-tune.service` (`/usr/local/sbin/pcie-aspm-tune.sh`) started at `01:36:04`, ran `powertop --auto-tune` at `01:36:16`, and was paused mid-run when the system entered `s2idle` at `01:36:17`.
   * On `s2idle` wake at `19:18:48` (`Lid opened.`):
     * **`amdgpu 0000:03:00.0`** again failed SMU resume (`error -62`), then hit `sdma0`/`sdma1`/`gfx_0.0.0` ring timeouts, triggered a kernel `WARNING` at `drivers/gpu/drm/amd/amdgpu/amdgpu_irq.c:670` (`amdgpu_irq_put`, `19:19:11`) during MODE1 reset, and caused GDM `gnome-shell` (`pid 3302`) to abort (`SIGABRT` at `19:19:18`, writing `/var/crash/_usr_bin_gnome-shell.60578.crash`).
     * **Both Thunderbolt xHCI controllers (`0000:09:00.0`, `0000:7f:00.0`)** died on resume (`Controller not ready at resume -19` / `HC died; cleaning up`).
     * `pcie-aspm-tune.sh` resumed at `19:18:49` and ran `powertop --time=10 --html=/tmp/aspm-powertop.APQ34R/powertop-after.html`, which segfaulted at `19:18:51` (`signal 11` in `libc.so.6`), writing `/var/crash/_usr_sbin_powertop.0.crash` (and failing `pcie-aspm-tune.service` at line 518).
   * Required power-button shutdown at `19:20:37–19:20:40`.
3. **Boot `0` (`19:26:17–19:26:47 EST`):** `update-notifier-crash` / `pkexec` launched `/usr/share/apport/apport-gtk` for `/var/crash/_usr_sbin_powertop.0.crash` (`powertop` 2.15-5: *"diagnose issues with power consumption and management"*), which produced the Ubuntu problem-report prompt mentioning power management.

### 2026-11-29 `s2idle` Lid-Close Wake Failure (Boot `-1`)

A subsequent lid-close `s2idle` cycle failed identically on `amdgpu` SMU resume and left the internal Retina panel dark with backlight on until forced power-off:

1. **`11:47:09–11:47:11`:** `Lid closed.` -> `PM: suspend entry (s2idle)`.
2. **`15:17:34`:** `Lid opened.` — `t2bce_core`, `t2bce_audio`, and `t2bce_vhci` resumed (Touch Bar lit up), while `amdgpu 0000:03:00.0` failed SMU resume (`SMU: No response msg_reg: 6 resp_reg: 0`, `resume of IP block <smu> failed -62`) and both Thunderbolt xHCI controllers (`0000:09:00.0`, `0000:7f:00.0`) died (`Controller not ready at resume -19`).
3. **`15:17:37–15:19:03`:** `sdma0`/`sdma1`/`gfx_0.0.0` ring timeouts, `MODE1 reset` (`VRAM is lost due to GPU reset!`), and `Xwayland` / `gnome-shell` `SIGABRT` closing the user session.
4. **`15:19:04–15:20:08`:** GDM (`org.gnome.Shell@gdm.service`) hit `dce_abm_set_pipe` / `dce_abm_set_level` `REG_WAIT timeout` and `Failed to open gpu '/dev/dri/card2': Timeout was reached`, falling back to `card1` (`i915`). Because Apple GMUX wires the internal Retina `eDP-1` panel exclusively to `card2` (`amdgpu`) and `card1` has no connected outputs, the backlight came on with no video until power-button shutdown at `15:20:05–15:20:08` (followed by `systemd-fsck` journal recovery on `boot 0`).

### 2026-11-30 `s2idle` Battery-Idle Suspend Wake Failure (Boot `-1`)

A subsequent `s2idle` failure occurred on battery idle despite `lid-lock.conf` blocking lid-triggered suspend:

1. **`lid-lock.conf` worked as intended:** Closing the lid did **not** trigger a `systemd-logind` suspend.
2. **`12:09:46` -> `12:24:47`:** Because the `2026-11-29` `gsettings` update had been canceled, GNOME `gsd-power` still had `sleep-inactive-battery-type='suspend'` and `sleep-inactive-battery-timeout=900`. After switching to battery power at `12:09:46`, GNOME triggered `s2idle` suspend 15m01s later at `12:24:47` (`PM: suspend entry (s2idle)`).
3. **`19:12:21–19:14:50`:** On wake at `19:12:21`, the system hit the same deterministic `s2idle` failure: `amdgpu 0000:03:00.0` SMU resume failed (`-62`) and both Thunderbolt xHCI controllers (`0000:09:00.0`, `0000:7f:00.0`) died (`-19`), followed by `sdma0`/`sdma1` ring timeouts, `gnome-shell` `SIGABRT` (`19:13:44`), GDM `MODE1 reset` (`19:14:15`), power-button shutdown (`19:14:26`), and `systemd-fsck` journal recovery / rotated `system.journal` on `boot 0` (`19:14:50`).
4. **Resolution (`2026-11-30`):** Applied and verified live `sleep-inactive-battery-type='nothing'` and `sleep-inactive-battery-timeout=0` via `gsettings` (see Solution 2 below).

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
5. **Why `s2idle` Deterministically Fails `amdgpu` & Thunderbolt on `MacBookPro16,1` (2026-11-29 Disassembly & Telemetry Audit):**
   * **`amdgpu.ko` skips `MODE1 reset` in `s2idle`:** Disassembly of `/lib/modules/7.3.4-3-t2-resolute/kernel/drivers/gpu/drm/amd/amdgpu/amdgpu.ko` shows `amdgpu_pmops_suspend_noirq` calls `amdgpu_acpi_should_gpu_reset()`, which checks `pm_suspend_target_state != PM_SUSPEND_TO_IDLE`. In S3 `deep`, `amdgpu` runs `MODE1 reset` on suspend and the platform power-cycles/re-initializes the GPU; in `s2idle`, `amdgpu` skips `MODE1 reset`, leaving the Navi 14 SMU wedged (`-62`) until a later `drm_sched_job_timedout` `MODE1 reset` recovers SMU (after VRAM loss and desktop crash).
   * **No ACPI `LPS0` / `S0ix` firmware support:** Boot logs report `ACPI: PM: (supports S0 S3 S4 S5)` only (no `LPS0`/`S0ix` setup, no `_PR*` power resources on those PCIe bridges, and `amdgpu` `Runtime PM not available`).
   * **Thunderbolt xHCI `-19` & `pcie-aspm-tune.sh` gap:** While `pmfix/pcie-aspm-tune.sh` protects Apple (`0x106b`) and AMD (`0x1002`) chains, it forces `L0s+L1`/`L1` ASPM and leaves `power/control=auto` (`D3hot`) across Intel Titan Ridge Thunderbolt bridges/controllers (`00:01.1`, `00:01.2`, `06..09`, `7c..7f`), and `pcie-aspm-suspend-guard.sh` only guards Broadcom Wi-Fi (`05:00.0`, `00:1c.0`). In S3 `deep`, Thunderbolt recovered via `USBSTS 0x401, Reinit`; in `s2idle`, both controllers died with `-19` (`-ENODEV`) on 4/4 tested wakes (`2026-11-24` x2, `2026-11-29`, `2026-11-30`).

---

## 4. Remediation Strategies & Solutions

### Solution 1: Switch from S3 `deep` to `s2idle`

`s2idle` (Suspend-to-Idle / Modern Standby) keeps the kernel running in a shallow idle sleep state without cutting power to the CPU core or PCIe buses. The hardware does not undergo full ACPI S3 link training upon wake.

> **Status Note (`2026-11-24` — Active Live, Failed `amdgpu` SMU Resume on 2/2 Tested Wakes):** `s2idle` remains active in `/etc/default/grub` (`mem_sleep_default=s2idle`, backup `/etc/default/grub.bak.20261123_224755`) and `/etc/systemd/sleep.conf.d/10-s2idle.conf` (`MemorySleepMode=s2idle`). While `s2idle` eliminated the silent S3 pre-wake deadlock, on `MacBookPro16,1` (`7.3.4-3-t2-resolute`) it hit deterministic `amdgpu` SMU `-62` resume failures on both tested wakes (`2026-11-24`). Until `amdgpu` `s2idle` resume is resolved, **Solution 2 (Disable Suspend / Display Blank & Lock)** is the most reliable option.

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

> **Status Note (`2026-11-29` — Active Live):** `pmfix/apply-lid-lock.sh` was applied live on `2026-11-29` (following dry-run verification via `--test-dir`). `/etc/systemd/logind.conf.d/lid-lock.conf` (`HandleLidSwitch=lock`, `HandleLidSwitchExternalPower=lock`, `HandleLidSwitchDocked=ignore`) is now **active live**; `systemd-logind` reloaded cleanly at `17:50:49` without interrupting the active session and was verified via `systemd-analyze cat-config systemd/logind.conf`.

1. **GNOME Power Settings:**
   * Settings $\to$ Power $\to$ **Automatic Suspend: Off**, or apply directly via `gsettings` (applied and verified live on `2026-11-30` with `sleep-inactive-battery-type='nothing'` and `sleep-inactive-battery-timeout=0`):
     ```bash
     gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type 'nothing'
     gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-timeout 0
     ```
2. **Automated Setup (`pmfix/apply-lid-lock.sh`):**
   Run the idempotent setup script with `sudo`:
   ```bash
   sudo bash /home/aaronkillen/Development/badram/pmfix/apply-lid-lock.sh
   ```
   For a non-root dry run against an isolated directory (skips `systemctl reload` and live checks):
   ```bash
   bash /home/aaronkillen/Development/badram/pmfix/apply-lid-lock.sh --test-dir <temp-dir>
   ```
   **What `apply-lid-lock.sh` configures and verifies:**
   * Installs `/etc/systemd/logind.conf.d/lid-lock.conf` (`0644`, backing up any pre-existing file) with:
     ```ini
     [Login]
     HandleLidSwitch=lock
     HandleLidSwitchExternalPower=lock
     HandleLidSwitchDocked=ignore
     ```
   * Applies the change non-disruptively via `systemctl reload systemd-logind` (`systemd-logind.service` uses `Type=notify-reload` / `SIGHUP`, so reloading applies the drop-in without disrupting active Wayland/GNOME sessions, unlike `restart`).
   * Verifies file mode/contents and checks `systemd-analyze cat-config systemd/logind.conf` and `systemctl status systemd-logind`.
3. **Manual equivalent steps (reference):**
   * Create `/etc/systemd/logind.conf.d/lid-lock.conf` with the `[Login]` block above (`HandleLidSwitch=lock`, `HandleLidSwitchExternalPower=lock`, `HandleLidSwitchDocked=ignore`).
   * Reload without restarting active sessions:
     ```bash
     sudo systemctl reload systemd-logind
     ```

#### Rollback / Reversion (Solution 2)

```bash
sudo bash /home/aaronkillen/Development/badram/pmfix/apply-lid-lock.sh --revert
gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-type 'suspend'
gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-battery-timeout 900
```

This backs up and removes `/etc/systemd/logind.conf.d/lid-lock.conf`, runs `systemctl reload systemd-logind` so default lid-switch behavior is restored without restarting active graphical sessions, and restores GNOME's default 15-minute battery-idle suspend policy.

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

> **Deferred Experimentation Backlog (`2026-12-11`):** For the structured next-step experimentation checklist—covering **Track A** (ACPI S3 `deep` isolation without `pcie-aspm-tune.service` / Thunderbolt ASPM), **Track B** (future `linux-t2` kernel re-evaluation), and **Track C** (global `AllowSuspend=no` hardening and `UPower` `CriticalPowerAction` alignment)—see [`../docs/plans/suspend-wake-experiment-backlog.md`](../docs/plans/suspend-wake-experiment-backlog.md).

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
