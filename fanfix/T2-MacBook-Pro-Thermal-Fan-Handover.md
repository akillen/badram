# Apple T2 MacBook Pro (`MacBookPro16,1`) Thermal & Fan Control Runbook

This document details the root cause investigation, AMD Navi 14 idle power testing, `macsmc_hwmon` kernel quirks, custom dual-sensor fan curves, verification telemetry, and rollback procedures for managing chassis heat and fan acoustics on the 2019 16-inch Apple MacBook Pro (`MacBookPro16,1`).

---

## 1. Problem & Baseline Telemetry (Dec 20–22, 2026)

At light desktop load (`load avg ~0.5–0.9`, `0–3%` GPU busy, `thermald`, `tlp`, and `pcie-aspm-tune` all active with normal background desktop processes), the MacBook Pro chassis felt noticeably hot—particularly on the underside, keyboard deck, and touchpad.

Baseline telemetry captured under Apple SMC default firmware fan control:

| Sensor / Metric | Identifier | Baseline Reading (Stock SMC) |
| :--- | :--- | :--- |
| **Bottom Skin** | `Ts0S` | `45.1–45.4 °C` |
| **Top Skin** | `Ts1S` | `44.1–44.9 °C` |
| **Touchpad** | `Ts2S` | `44.4–44.9 °C` |
| **Right Fin** | `Th1H` | `63.4–66.6 °C` |
| **Left Fin** | `Th2H` | `58.1–60.8 °C` |
| **GPU Die** | `TGDD` | `66–70 °C` |
| **CPU Die** | `TCXC` | `63–68 °C` |
| **Heatpipe Power** | `PHPC` | `28.0 W` |
| **Total AC Draw** | `PSTR` | `40.3–43.2 W` |
| **Fan 0 / Fan 1** | `fan1` / `fan2` | `2,466–3,769 RPM` / `2,299–3,511 RPM` |

Under the default Apple SMC curve, fans lingered too low until skin temperatures reached `~45 °C` and dies reached `~68–70 °C`, allowing the shared vapor/heatpipe assembly and aluminum unibody to heat-soak before ramping to `~51%` (`3,740–3,769 / 3,470–3,511 RPM`).

---

## 2. Root Cause — AMD Navi 14 dGPU Idle Power & Live A/B Test

### Why the Heatpipe Sees ~17–19 W at Idle
Per [`../graphics fix.md`](../graphics%20fix.md), `amdgpu-off.service` is intentionally disabled so USB-C external displays remain functional. As a result, the AMD Radeon Pro 5300M / 5500M (Navi 14) dGPU (`0000:03:00.0`) drives the internal `3072×1920` Retina panel (`card2-eDP-1`) full-time.

Even when `GFXOFF` is actively engaged (`sclk: S: 0Mhz *`, `gpu_busy_percent: 0%`), `pp_dpm_mclk` remains locked at `736–750 MHz` due to the short vertical blanking interval on the high-DPI Retina panel. That VRAM clock floor causes the dGPU to dissipate `14–15 W` PPT (`17.3–19.0 W` total board power on `PZ2G`) continuously into the shared CPU/GPU heatpipe.

### Live A/B DPM Power Test (Dec 21, 2026)
To determine whether AMD dynamic power management overrides could materially cut this idle load without hurting display stability, three DPM states were measured live:

| DPM Profile (`power_dpm_force_performance_level` + `pp_power_profile_mode`) | dGPU PPT | Board Power (`PZ2G`) | Clocks Observed |
| :--- | :--- | :--- | :--- |
| `auto` + `BOOTUP_DEFAULT` | `15.0 W` | `17.36 W` | `socclk`/`fclk` `1085 MHz`, `mclk` `736–750 MHz` |
| `manual` + `POWER_SAVING (2)` | `14.0 W` | `16.77 W` | `socclk`/`fclk` `844 MHz`, `mclk` `736–750 MHz` |
| `low` DPM | `14.0 W` | `16.82 W` | `socclk`/`fclk` `844 MHz`, `mclk` `736–750 MHz` |

### Conclusion
`POWER_SAVING` and `low` only trim `socclk`/`fclk` (`1085 → 844 MHz`) and save `~0.5 W`, leaving `mclk` locked at `736–750 MHz`. Therefore, `/etc/udev/rules.d/30-amdgpu-pm.rules` stays on `auto` to prevent the periodic dual-monitor stutter documented in [`../graphics fix.md`](../graphics%20fix.md).

* **To eliminate the `~17 W` heat load at the source** (when no external monitor is needed): switch to the Intel UHD 630 iGPU (`dgpu-off` or re-enable `amdgpu-off.service`).
* **When keeping USB-C external display capability active**: use proactive userspace fan curves (`t2-fan-control`) so the cooling system removes that baseline thermal load before the chassis heat-soaks.

---

## 3. Quirks & Gotchas (`7.3.4-3-t2-resolute` `macsmc_hwmon` Kernel Shift)

* **Legacy `applesmc` sysfs paths are gone:** On the T2 Linux `7.3.4-3-t2-resolute` kernel, `/sys/devices/platform/applesmc.768/` (`fan*_manual`, `fan*_output`) no longer exists. Apple SMC sensors and fans are now exposed through **`macsmc_hwmon`** under `/sys/class/hwmon/hwmon*`, using `fan*_target` (and exposing no `pwm*` files).
* **Standard T2/MacBook fan daemons fail out of the box:** Both `mbpfan` and stock/unpatched `t2fanrd` hardcode `applesmc` paths and fail with `Fan not found`.
* **`macsmc_hwmon` `fan_control` defaults to `N`:** Verified via `objdump -d` on `macsmc-hwmon.ko`: the module parameter `fan_control` defaults to `N`, causing writes to `fan*_target` to fail with `-EOPNOTSUPP` even though sysfs file permissions are `0644`.
  * Persist unlock via `/etc/modprobe.d/macsmc-fan.conf`:
    ```text
    options macsmc_hwmon fan_control=1
    ```
  * Unlock at runtime by writing `Y` to `/sys/module/macsmc_hwmon/parameters/fan_control` (also enforced in `t2-fan-control.service` `ExecStartPre`).
  * Writing `0` to `fan*_target` clears the SMC manual bit (`FS! `) and immediately returns that fan to Apple SMC automatic firmware control.
* **Boundary jitter & acoustic beat avoidance:**
  * Clamping target writes to `[fan_min + 20, fan_max - 20]` avoids `-EINVAL` errors from boundary rounding/jitter.
  * Mapping a single target percentage proportionally across `fan1` (`1836–5616 RPM`, clamped `1856–5596`) and `fan2` (`1700–5200 RPM`, clamped `1720–5180`) preserves Apple's exact `0.926` (`1700 / 1836`) fan speed ratio and prevents acoustic beat frequencies.

---

## 4. Solution Architecture, Curve Presets & Usage

### Repository Files & Installed System Locations

| Repo File | Installed System Path | Role |
| :--- | :--- | :--- |
| [`../fix-t2-fans.sh`](../fix-t2-fans.sh) | *(repo runner)* | Top-level wrapper calling `fanfix/apply-fan-fix.sh` |
| [`apply-fan-fix.sh`](apply-fan-fix.sh) | *(installer)* | Enables `macsmc_hwmon` `fan_control`, backs up/installs config, daemon, CLI, and systemd unit |
| [`revert-fan-fix.sh`](revert-fan-fix.sh) | *(uninstaller)* | Stops/disables service, releases fans (`fan*_target=0`), resets `fan_control=N`, removes installed files |
| [`t2-fan-control.py`](t2-fan-control.py) | `/usr/local/sbin/t2-fan-control` | `macsmc_hwmon`-native Python daemon (`--status`, `--release`, `--config`) |
| [`t2-fan`](t2-fan) | `/usr/local/bin/t2-fan` | User CLI (`status`, `watch`, `mode`) |
| [`t2-fan-control.conf`](t2-fan-control.conf) | `/etc/t2-fan-control.conf` | Runtime configuration (`PRESET`, polling, EMA, ramp limits, hysteresis, resync) |
| [`t2-fan-control.service`](t2-fan-control.service) | `/etc/systemd/system/t2-fan-control.service` | Systemd unit (`ExecStartPre` unlock, `SIGHUP` reload, `ExecStopPost` `--release`) |
| *(generated by installer)* | `/etc/modprobe.d/macsmc-fan.conf` | Persists `options macsmc_hwmon fan_control=1` across reboots |

### Curve Presets (`fanfix/t2-fan-control.py`)

For active presets, the daemon evaluates `max(die_pct, skin_pct)` using `die = max(CPU TCXC, GPU TGDD)` and `skin = max(Bottom Ts0S, Top Ts1S)`:

| Preset | Die Curve (`°C → %`) | Skin Curve (`°C → %`) | Intended Use |
| :--- | :--- | :--- | :--- |
| `quiet` | `54→0%, 64→25%, 74→50%, 84→80%, 92→100%` | `39→0%, 43→30%, 46→55%, 49→85%, 52→100%` | Low-noise priority; tolerates warmer chassis |
| **`balanced`** *(default)* | `50→0%, 58→25%, 68→55%, 78→80%, 86→100%` | `37→0%, 41→35%, 44→60%, 47→82%, 50→100%` | Daily driver; keeps skin near `~40 °C` under Navi 14 idle load |
| `cool` | `46→0%, 54→35%, 62→65%, 72→88%, 82→100%` | `34→0%, 38→45%, 41→70%, 44→88%, 47→100%` | Sustained builds, gaming, or warm ambient rooms |
| `auto` | — | — | Releases fans (`fan*_target=0`) back to Apple SMC firmware |

### Key Control Loop Features (`t2-fan-control.conf` defaults)
* **Dual die + skin tracking:** Responds to both fast silicon spikes (`TCXC`/`TGDD`) and chassis heat-soak (`Ts0S`/`Ts1S`).
* **EMA smoothing (`EMA_ALPHA=0.35`, `POLL_SECONDS=2.0`):** Filters transient 1-second sensor spikes without sluggishness.
* **Asymmetric ramp limits (`MAX_RAMP_UP_RPM=200`, `MAX_RAMP_DOWN_RPM=80`):** Responds quickly to rising heat while ramping down smoothly to avoid audible fan hunting.
* **Hysteresis (`HYSTERESIS_RPM=50`):** Avoids unnecessary sysfs writes for minor jitter.
* **Periodic post-suspend resync (`RESYNC_TICKS=10`):** Re-reads `fan*_target` every 10 ticks (~20 s) and re-applies the target if SMC firmware cleared manual control across suspend/wake.
* **Safe SMC auto-release:** `SIGTERM` / `SIGINT` handlers and `ExecStopPost=-/usr/local/sbin/t2-fan-control --release` guarantee fans return to Apple SMC automatic control whenever the daemon stops or crashes.

### Commands

```bash
# Install and start the fan control service
sudo /home/aaronkillen/Development/badram/fix-t2-fans.sh

# Check live temperatures, power draw, fan RPMs, and active preset (no root needed)
t2-fan status

# Watch live telemetry (default: 2s interval)
t2-fan watch

# Switch preset live (persists to /etc/t2-fan-control.conf and reloads/stops service)
sudo t2-fan mode balanced
sudo t2-fan mode cool
sudo t2-fan mode quiet
sudo t2-fan mode auto
```

---

## 5. Verified Post-Install Results (Dec 22, 2026)

Comparison on `MacBookPro16,1` at equivalent light desktop load (`PZ2G` dGPU power ~`17.55 W`):

| Metric | Before (Stock SMC, `17.5–19.0 W` dGPU) | After (`balanced` Preset, `17.55 W` dGPU) | Delta |
| :--- | :--- | :--- | :--- |
| **Bottom Skin (`Ts0S`)** | `45.1–45.4 °C` | `40.1 °C` | **−5.0 to −5.3 °C** |
| **Top Skin (`Ts1S`)** | `44.1–44.9 °C` | `39.9 °C` | **−4.2 to −5.0 °C** |
| **Touchpad (`Ts2S`)** | `44.4–44.9 °C` | `40.0 °C` | **−4.4 to −4.9 °C** |
| **GPU Die (`TGDD`)** | `66–70 °C` | `62.0 °C` | **−4 to −8 °C** |
| **CPU Die (`TCXC`)** | `63–68 °C` | `57.0 °C` | **−6 to −11 °C** |
| **Right Fin (`Th1H`)** | `63.4–66.6 °C` | `58.9 °C` | **−4.5 to −7.7 °C** |
| **Left Fin (`Th2H`)** | `58.1–60.8 °C` | `52.9 °C` | **−5.2 to −7.9 °C** |
| **Settled Fans (`fan1` / `fan2`)** | `3,740–3,769 / 3,470–3,511 RPM` (`51%`) | `3,223 / 2,944 RPM` (`36–37%`) | **−500+ RPM quieter & cooler** |

Because proactive airflow prevents the aluminum chassis and heatpipe from heat-soaking, the system settles at both significantly lower temperatures (`4–11 °C` cooler across dies, fins, and skin) and lower steady-state fan RPM (`36–37%` vs `51%`).

---

## 6. Rollback / Reversion

### Automated Revert
```bash
sudo /home/aaronkillen/Development/badram/fanfix/revert-fan-fix.sh
```
*(Stops and disables `t2-fan-control.service`, releases `fan*_target` to `0`, sets `fan_control=N`, removes `/etc/modprobe.d/macsmc-fan.conf`, binaries, and unit file, and backs up `/etc/t2-fan-control.conf` to `/etc/t2-fan-control.conf.bak`.)*

### Equivalent Manual Rollback
```bash
sudo systemctl disable --now t2-fan-control.service
for f in /sys/class/hwmon/hwmon*/fan*_target; do
    echo 0 | sudo tee "$f" >/dev/null
done
echo N | sudo tee /sys/module/macsmc_hwmon/parameters/fan_control >/dev/null
sudo rm -f /etc/modprobe.d/macsmc-fan.conf /etc/systemd/system/t2-fan-control.service \
    /usr/local/sbin/t2-fan-control /usr/local/bin/t2-fan
sudo systemctl daemon-reload
```
