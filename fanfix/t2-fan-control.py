#!/usr/bin/env python3
"""macsmc_hwmon-native thermal and fan control daemon for Apple T2 MacBook Pro."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import threading
import time
from typing import Dict, List, Optional, Tuple

DEFAULT_CONFIG_PATH = Path("/etc/t2-fan-control.conf")
HWMON_ROOT = Path("/sys/class/hwmon")
FAN_CONTROL_PARAM = Path("/sys/module/macsmc_hwmon/parameters/fan_control")
SERVICE_NAME = "t2-fan-control.service"

Curve = List[Tuple[float, float]]

CURVES: Dict[str, Dict[str, Curve]] = {
    "quiet": {
        "die": [(54.0, 0.0), (64.0, 0.25), (74.0, 0.50), (84.0, 0.80), (92.0, 1.0)],
        "skin": [(39.0, 0.0), (43.0, 0.30), (46.0, 0.55), (49.0, 0.85), (52.0, 1.0)],
    },
    "balanced": {
        "die": [(50.0, 0.0), (58.0, 0.25), (68.0, 0.55), (78.0, 0.80), (86.0, 1.0)],
        "skin": [(37.0, 0.0), (41.0, 0.35), (44.0, 0.60), (47.0, 0.82), (50.0, 1.0)],
    },
    "cool": {
        "die": [(46.0, 0.0), (54.0, 0.35), (62.0, 0.65), (72.0, 0.88), (82.0, 1.0)],
        "skin": [(34.0, 0.0), (38.0, 0.45), (41.0, 0.70), (44.0, 0.88), (47.0, 1.0)],
    },
}
VALID_PRESETS = tuple(list(CURVES.keys()) + ["auto"])
SMC_CODE_RE = re.compile(r"\(([A-Za-z0-9]+)\)\s*$")


@dataclass
class Config:
    preset: str = "balanced"
    poll_seconds: float = 2.0
    ema_alpha: float = 0.35
    max_ramp_up_rpm: int = 200
    max_ramp_down_rpm: int = 80
    hysteresis_rpm: int = 50
    resync_ticks: int = 10


@dataclass
class FanChannel:
    index: int
    label: str
    input_path: Path
    target_path: Path
    min_path: Path
    max_path: Path
    fmin: int
    fmax: int


@dataclass
class HwmonSensors:
    macsmc_dir: Path
    amdgpu_dir: Optional[Path]
    coretemp_dir: Optional[Path]
    mac_temps: Dict[str, Path]
    mac_powers: Dict[str, Path]
    coretemp_labels: Dict[str, Path]
    amdgpu_labels: Dict[str, Path]
    fans: List[FanChannel]


def log_info(msg: str) -> None:
    print(f"[t2-fan-control] {msg}", file=sys.stderr, flush=True)


def log_warn(msg: str) -> None:
    print(f"[t2-fan-control] WARNING: {msg}", file=sys.stderr, flush=True)


def read_text(path: Path) -> Optional[str]:
    try:
        return path.read_text(encoding="utf-8").strip()
    except OSError:
        return None


def read_int(path: Path) -> Optional[int]:
    raw = read_text(path)
    if raw is None:
        return None
    try:
        return int(raw)
    except ValueError:
        return None


def write_int(path: Path, value: int) -> bool:
    try:
        path.write_text(f"{value}\n", encoding="utf-8")
        return True
    except OSError as exc:
        log_warn(f"Failed writing {value} to {path}: {exc}")
        return False


def load_config(config_path: Path) -> Tuple[Config, bool]:
    cfg = Config()
    if not config_path.exists():
        return cfg, False

    raw_text = read_text(config_path)
    if raw_text is None:
        log_warn(f"Could not read {config_path}; using defaults")
        return cfg, False

    for lineno, raw_line in enumerate(raw_text.splitlines(), start=1):
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            log_warn(f"{config_path}:{lineno}: ignoring malformed line")
            continue
        key, val = line.split("=", 1)
        key = key.strip().upper()
        val = val.split("#", 1)[0].strip().strip("\"'")

        try:
            if key == "PRESET":
                preset = val.lower()
                if preset in VALID_PRESETS:
                    cfg.preset = preset
                else:
                    log_warn(f"{config_path}:{lineno}: unknown PRESET '{val}', keeping '{cfg.preset}'")
            elif key == "POLL_SECONDS":
                v = float(val)
                if 0.2 <= v <= 30.0:
                    cfg.poll_seconds = v
                else:
                    log_warn(f"{config_path}:{lineno}: POLL_SECONDS out of range [0.2, 30.0]")
            elif key == "EMA_ALPHA":
                v = float(val)
                if 0.0 < v <= 1.0:
                    cfg.ema_alpha = v
                else:
                    log_warn(f"{config_path}:{lineno}: EMA_ALPHA out of range (0.0, 1.0]")
            elif key == "MAX_RAMP_UP_RPM":
                v = int(val)
                if v > 0:
                    cfg.max_ramp_up_rpm = v
            elif key == "MAX_RAMP_DOWN_RPM":
                v = int(val)
                if v > 0:
                    cfg.max_ramp_down_rpm = v
            elif key == "HYSTERESIS_RPM":
                v = int(val)
                if v >= 0:
                    cfg.hysteresis_rpm = v
            elif key == "RESYNC_TICKS":
                v = int(val)
                if v >= 1:
                    cfg.resync_ticks = v
        except ValueError:
            log_warn(f"{config_path}:{lineno}: invalid value '{val}' for {key}")

    return cfg, True


def find_hwmon_dirs() -> Dict[str, Path]:
    found: Dict[str, Path] = {}
    if not HWMON_ROOT.exists():
        return found
    for entry in sorted(HWMON_ROOT.glob("hwmon*")):
        name = read_text(entry / "name")
        if name and name not in found:
            found[name] = entry
    return found


def map_smc_inputs(hwmon_dir: Path, prefix: str) -> Dict[str, Path]:
    mapped: Dict[str, Path] = {}
    for label_path in sorted(hwmon_dir.glob(f"{prefix}*_label")):
        label = read_text(label_path)
        if not label:
            continue
        match = SMC_CODE_RE.search(label)
        if not match:
            continue
        code = match.group(1)
        input_path = label_path.with_name(label_path.name.replace("_label", "_input"))
        if input_path.exists():
            mapped[code] = input_path
    return mapped


def map_plain_labels(hwmon_dir: Optional[Path], prefix: str) -> Dict[str, Path]:
    mapped: Dict[str, Path] = {}
    if hwmon_dir is None:
        return mapped
    for label_path in sorted(hwmon_dir.glob(f"{prefix}*_label")):
        label = read_text(label_path)
        if not label:
            continue
        input_path = label_path.with_name(label_path.name.replace("_label", "_input"))
        if input_path.exists():
            mapped[label] = input_path
    return mapped


def discover_fans(macsmc_dir: Path) -> List[FanChannel]:
    fans: List[FanChannel] = []
    fan_inputs = sorted(
        macsmc_dir.glob("fan*_input"),
        key=lambda p: int(re.search(r"fan(\d+)_input", p.name).group(1)),  # type: ignore[union-attr]
    )
    for input_path in fan_inputs:
        match = re.search(r"fan(\d+)_input", input_path.name)
        if not match:
            continue
        idx = int(match.group(1))
        target_path = macsmc_dir / f"fan{idx}_target"
        min_path = macsmc_dir / f"fan{idx}_min"
        max_path = macsmc_dir / f"fan{idx}_max"
        label_path = macsmc_dir / f"fan{idx}_label"
        if not (target_path.exists() and min_path.exists() and max_path.exists()):
            continue
        fmin = read_int(min_path)
        fmax = read_int(max_path)
        if fmin is None or fmax is None or fmax <= fmin:
            continue
        label = read_text(label_path) or f"Fan {idx}"
        fans.append(
            FanChannel(
                index=idx,
                label=label,
                input_path=input_path,
                target_path=target_path,
                min_path=min_path,
                max_path=max_path,
                fmin=fmin,
                fmax=fmax,
            )
        )
    return fans


def discover_sensors() -> HwmonSensors:
    dirs = find_hwmon_dirs()
    macsmc_dir = dirs.get("macsmc_hwmon")
    if macsmc_dir is None:
        raise RuntimeError("macsmc_hwmon not found under /sys/class/hwmon")

    amdgpu_dir = dirs.get("amdgpu")
    coretemp_dir = dirs.get("coretemp")

    return HwmonSensors(
        macsmc_dir=macsmc_dir,
        amdgpu_dir=amdgpu_dir,
        coretemp_dir=coretemp_dir,
        mac_temps=map_smc_inputs(macsmc_dir, "temp"),
        mac_powers=map_smc_inputs(macsmc_dir, "power"),
        coretemp_labels=map_plain_labels(coretemp_dir, "temp"),
        amdgpu_labels=map_plain_labels(amdgpu_dir, "temp"),
        fans=discover_fans(macsmc_dir),
    )


def read_temp_c(path: Optional[Path]) -> Optional[float]:
    if path is None:
        return None
    millideg = read_int(path)
    if millideg is None:
        return None
    return millideg / 1000.0


def read_power_w(path: Optional[Path]) -> Optional[float]:
    if path is None:
        return None
    microwatts = read_int(path)
    if microwatts is None:
        return None
    return microwatts / 1_000_000.0


def read_cpu_temp(sensors: HwmonSensors) -> Tuple[Optional[float], str]:
    for code in ("TCXC", "TC0F"):
        val = read_temp_c(sensors.mac_temps.get(code))
        if val is not None:
            return val, code
    val = read_temp_c(sensors.coretemp_labels.get("Package id 0"))
    if val is not None:
        return val, "coretemp:Package id 0"
    return None, "unavailable"


def read_gpu_temp(sensors: HwmonSensors) -> Tuple[Optional[float], str]:
    for code in ("TGDD", "TGDF"):
        val = read_temp_c(sensors.mac_temps.get(code))
        if val is not None and -10.0 < val < 150.0:
            return val, code
    for label in ("edge", "junction"):
        val = read_temp_c(sensors.amdgpu_labels.get(label))
        if val is not None and -10.0 < val < 150.0:
            return val, f"amdgpu:{label}"
    return None, "unavailable"


def read_skin_temps(sensors: HwmonSensors) -> Tuple[Optional[float], Optional[float]]:
    ts0s = read_temp_c(sensors.mac_temps.get("Ts0S"))
    ts1s = read_temp_c(sensors.mac_temps.get("Ts1S"))
    return ts0s, ts1s


def eval_curve(temp: float, points: Curve) -> float:
    if temp <= points[0][0]:
        return points[0][1]
    if temp >= points[-1][0]:
        return points[-1][1]
    for (t0, p0), (t1, p1) in zip(points, points[1:]):
        if t0 <= temp <= t1:
            span = t1 - t0
            if span <= 0.0:
                return p1
            return p0 + ((temp - t0) / span) * (p1 - p0)
    return points[-1][1]


def compute_target_pct(
    die_temp: Optional[float], skin_temp: Optional[float], preset: str
) -> Tuple[float, float, float]:
    curve = CURVES[preset]
    die_pct = eval_curve(die_temp, curve["die"]) if die_temp is not None else 0.0
    skin_pct = eval_curve(skin_temp, curve["skin"]) if skin_temp is not None else 0.0
    if die_temp is None and skin_temp is None:
        return 0.5, 0.0, 0.0
    return max(die_pct, skin_pct), die_pct, skin_pct


def pct_to_rpm(pct: float, fmin: int, fmax: int) -> int:
    lo = fmin + 20
    hi = fmax - 20
    if hi <= lo:
        return fmin
    clamped = max(0.0, min(1.0, pct))
    return int(round(lo + clamped * (hi - lo)))


def rpm_to_pct(rpm: Optional[int], fmin: int, fmax: int) -> Optional[float]:
    if rpm is None or fmax <= fmin:
        return None
    pct = ((rpm - fmin) / (fmax - fmin)) * 100.0
    return max(0.0, min(100.0, pct))


def release_fans(sensors: HwmonSensors) -> bool:
    ok = True
    for fan in sensors.fans:
        if not write_int(fan.target_path, 0):
            ok = False
    return ok


def get_service_state() -> str:
    try:
        res = subprocess.run(
            ["systemctl", "is-active", SERVICE_NAME],
            capture_output=True,
            text=True,
            timeout=2,
            check=False,
        )
        stdout = res.stdout.strip()
        if stdout:
            return stdout.splitlines()[0]
        return "unavailable"
    except (OSError, subprocess.SubprocessError):
        return "unknown"


def fmt_temp(val: Optional[float]) -> str:
    return f"{val:5.1f} °C" if val is not None else "   n/a  "


def fmt_watts(val: Optional[float]) -> str:
    return f"{val:5.2f} W" if val is not None else "  n/a  "


def print_status(config_path: Path) -> int:
    try:
        sensors = discover_sensors()
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1

    cfg, cfg_exists = load_config(config_path)
    fan_control = read_text(FAN_CONTROL_PARAM) or "unavailable"
    svc_state = get_service_state()

    cpu_temp, cpu_src = read_cpu_temp(sensors)
    gpu_temp, gpu_src = read_gpu_temp(sensors)
    ts0s, ts1s = read_skin_temps(sensors)
    th1h = read_temp_c(sensors.mac_temps.get("Th1H"))
    th2h = read_temp_c(sensors.mac_temps.get("Th2H"))
    ts2s = read_temp_c(sensors.mac_temps.get("Ts2S"))

    pz2g = read_power_w(sensors.mac_powers.get("PZ2G"))
    pstr = read_power_w(sensors.mac_powers.get("PSTR"))

    die_vals = [v for v in (cpu_temp, gpu_temp) if v is not None]
    skin_vals = [v for v in (ts0s, ts1s) if v is not None]
    die_temp = max(die_vals) if die_vals else None
    skin_temp = max(skin_vals) if skin_vals else None

    if cfg.preset == "auto":
        computed_pct: Optional[float] = None
        die_pct = 0.0
        skin_pct = 0.0
    else:
        computed_pct, die_pct, skin_pct = compute_target_pct(die_temp, skin_temp, cfg.preset)

    cfg_note = str(config_path) if cfg_exists else f"{config_path} (not found; using defaults)"

    print("Apple T2 Fan Control Status (macsmc_hwmon)")
    print("==========================================")
    print(f"Service        : {SERVICE_NAME} ({svc_state})")
    print(f"Config         : {cfg_note}")
    print(f"Active Preset  : {cfg.preset}")
    print(f"Kernel Param   : fan_control={fan_control} ({FAN_CONTROL_PARAM})")
    print(f"Hwmon Device   : {sensors.macsmc_dir}")
    print()
    print("Fans:")
    for fan in sensors.fans:
        cur_rpm = read_int(fan.input_path)
        cur_tgt = read_int(fan.target_path)
        cur_pct = rpm_to_pct(cur_rpm, fan.fmin, fan.fmax)
        cur_str = f"{cur_rpm:4d} RPM" if cur_rpm is not None else " n/a    "
        pct_str = f"{cur_pct:5.1f}%" if cur_pct is not None else "  n/a "
        tgt_str = f"{cur_tgt:4d} RPM" if cur_tgt is not None else " n/a"
        if computed_pct is None:
            preset_str = "SMC auto (0)"
        else:
            preset_rpm = pct_to_rpm(computed_pct, fan.fmin, fan.fmax)
            preset_str = f"{preset_rpm:4d} RPM ({computed_pct * 100.0:5.1f}%)"
        print(
            f"  fan{fan.index} ({fan.label}): {cur_str} [{pct_str}] | "
            f"target={tgt_str} | range={fan.fmin}-{fan.fmax} | curve={preset_str}"
        )

    print()
    print("Temperatures:")
    print(f"  CPU Die ({cpu_src:8s}) : {fmt_temp(cpu_temp)}")
    print(f"  GPU Die ({gpu_src:8s}) : {fmt_temp(gpu_temp)}")
    print(f"  Bottom Skin (Ts0S) : {fmt_temp(ts0s)}")
    print(f"  Top Skin    (Ts1S) : {fmt_temp(ts1s)}")
    print(f"  Right Fin   (Th1H) : {fmt_temp(th1h)}")
    print(f"  Left Fin    (Th2H) : {fmt_temp(th2h)}")
    print(f"  Touchpad    (Ts2S) : {fmt_temp(ts2s)}")
    if computed_pct is not None:
        print(
            f"  Curve Drivers      : die={fmt_temp(die_temp).strip()} ({die_pct * 100.0:.1f}%), "
            f"skin={fmt_temp(skin_temp).strip()} ({skin_pct * 100.0:.1f}%) -> {computed_pct * 100.0:.1f}%"
        )

    print()
    print("Power:")
    print(f"  dGPU Average (PZ2G): {fmt_watts(pz2g)}")
    print(f"  System Total (PSTR): {fmt_watts(pstr)}")
    return 0


def run_daemon(config_path: Path) -> int:
    try:
        sensors = discover_sensors()
    except RuntimeError as exc:
        log_warn(str(exc))
        return 1

    if not sensors.fans:
        log_warn("No controllable fan*_target sysfs files found under macsmc_hwmon")
        return 1

    wake_event = threading.Event()
    stop_requested = False
    reload_requested = False

    def handle_stop(signum: int, _frame: object) -> None:
        nonlocal stop_requested
        stop_requested = True
        wake_event.set()

    def handle_reload(signum: int, _frame: object) -> None:
        nonlocal reload_requested
        reload_requested = True
        wake_event.set()

    signal.signal(signal.SIGTERM, handle_stop)
    signal.signal(signal.SIGINT, handle_stop)
    signal.signal(signal.SIGHUP, handle_reload)

    cfg, _ = load_config(config_path)
    log_info(
        f"Started on {sensors.macsmc_dir} (preset={cfg.preset}, poll={cfg.poll_seconds}s, "
        f"fans={len(sensors.fans)})"
    )

    ema_die: Optional[float] = None
    ema_skin: Optional[float] = None
    current_rpms: Dict[int, Optional[int]] = {fan.index: None for fan in sensors.fans}
    ticks_since_resync = 0
    auto_released = False

    try:
        while not stop_requested:
            if reload_requested:
                reload_requested = False
                prev_preset = cfg.preset
                cfg, _ = load_config(config_path)
                log_info(f"Reloaded config {config_path} (preset={cfg.preset})")
                if cfg.preset != prev_preset:
                    auto_released = False
                    ticks_since_resync = 0

            if cfg.preset == "auto":
                if not auto_released:
                    release_fans(sensors)
                    current_rpms = {fan.index: None for fan in sensors.fans}
                    auto_released = True
                    log_info("Preset 'auto': released fans to Apple SMC firmware")
                wake_event.wait(timeout=max(cfg.poll_seconds, 5.0))
                wake_event.clear()
                continue

            cpu_temp, _ = read_cpu_temp(sensors)
            gpu_temp, _ = read_gpu_temp(sensors)
            ts0s, ts1s = read_skin_temps(sensors)

            die_vals = [v for v in (cpu_temp, gpu_temp) if v is not None]
            skin_vals = [v for v in (ts0s, ts1s) if v is not None]
            raw_die = max(die_vals) if die_vals else None
            raw_skin = max(skin_vals) if skin_vals else None

            if raw_die is not None:
                ema_die = raw_die if ema_die is None else (cfg.ema_alpha * raw_die + (1.0 - cfg.ema_alpha) * ema_die)
            if raw_skin is not None:
                ema_skin = raw_skin if ema_skin is None else (cfg.ema_alpha * raw_skin + (1.0 - cfg.ema_alpha) * ema_skin)

            pct, _, _ = compute_target_pct(ema_die, ema_skin, cfg.preset)

            ticks_since_resync += 1
            do_resync = ticks_since_resync >= cfg.resync_ticks
            if do_resync:
                ticks_since_resync = 0

            for fan in sensors.fans:
                desired_rpm = pct_to_rpm(pct, fan.fmin, fan.fmax)
                cur_rpm = current_rpms[fan.index]

                if cur_rpm is None:
                    live_rpm = read_int(fan.input_path)
                    if live_rpm is not None:
                        lo = fan.fmin + 20
                        hi = fan.fmax - 20
                        cur_rpm = max(lo, min(hi, live_rpm))
                    else:
                        cur_rpm = desired_rpm

                delta = desired_rpm - cur_rpm
                if abs(delta) < cfg.hysteresis_rpm:
                    next_rpm = cur_rpm
                elif delta > 0:
                    next_rpm = cur_rpm + min(delta, cfg.max_ramp_up_rpm)
                else:
                    next_rpm = cur_rpm - min(-delta, cfg.max_ramp_down_rpm)

                need_write = current_rpms[fan.index] is None or next_rpm != current_rpms[fan.index]
                if not need_write and do_resync:
                    sysfs_target = read_int(fan.target_path)
                    if sysfs_target != next_rpm:
                        log_info(
                            f"fan{fan.index}_target drifted ({sysfs_target} != {next_rpm}); re-syncing"
                        )
                        need_write = True

                if need_write:
                    if write_int(fan.target_path, next_rpm):
                        current_rpms[fan.index] = next_rpm
                else:
                    current_rpms[fan.index] = next_rpm

            wake_event.wait(timeout=cfg.poll_seconds)
            wake_event.clear()
    finally:
        log_info("Releasing fans to Apple SMC firmware control")
        release_fans(sensors)

    return 0


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="macsmc_hwmon thermal and fan control for Apple T2 MacBook Pro"
    )
    group = parser.add_mutually_exclusive_group()
    group.add_argument(
        "--status",
        action="store_true",
        help="Print current fan speeds, temperatures, power, and active curve target (read-only)",
    )
    group.add_argument(
        "--release",
        action="store_true",
        help="Release fans back to Apple SMC automatic firmware control (writes 0 to fan*_target)",
    )
    parser.add_argument(
        "--config",
        type=Path,
        default=DEFAULT_CONFIG_PATH,
        help=f"Path to configuration file (default: {DEFAULT_CONFIG_PATH})",
    )
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)

    if args.status:
        return print_status(args.config)

    if args.release:
        try:
            sensors = discover_sensors()
        except RuntimeError as exc:
            log_warn(str(exc))
            return 1
        return 0 if release_fans(sensors) else 1

    return run_daemon(args.config)


if __name__ == "__main__":
    sys.exit(main())
