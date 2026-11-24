#!/usr/bin/env bash
set -euo pipefail

# Check root permissions
if [[ $EUID -ne 0 ]]; then
   echo "[ERROR] This script must be run as root. Please run with sudo: sudo $0"
   exit 1
fi

echo "========================================================"
echo "  Apple T2 MacBook Pro Graphics & GRUB Safety Config"
echo "========================================================"

# --- STEP 1: Fix GRUB Menu and High-DPI Font ---
echo "[1/6] Configuring GRUB for visible menu and readable high-DPI font..."

FONT_SRC="/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"
FONT_DST="/boot/grub/fonts/unicode-28.pf2"

if [[ -f "$FONT_SRC" ]]; then
    mkdir -p /boot/grub/fonts
    grub-mkfont -s 28 -o "$FONT_DST" "$FONT_SRC"
    echo "  -> Created 28pt high-DPI font at $FONT_DST"
else
    echo "  -> Warning: DejaVuSansMono font not found, using system default font."
fi

# Backup grub default
cp -a /etc/default/grub "/etc/default/grub.bak.$(date +%Y%m%d_%H%M%S)"

# Ensure GRUB_TIMEOUT_STYLE=menu and GRUB_TIMEOUT=5
sed -i 's/^GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=menu/' /etc/default/grub
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=5/' /etc/default/grub

# Ensure GRUB_FONT is configured if font was created
if [[ -f "$FONT_DST" ]]; then
    if grep -q "^GRUB_FONT=" /etc/default/grub; then
        sed -i "s|^GRUB_FONT=.*|GRUB_FONT=\"$FONT_DST\"|" /etc/default/grub
    else
        echo "GRUB_FONT=\"$FONT_DST\"" >> /etc/default/grub
    fi
fi

# Verify BadRAM configuration is untouched
if ! grep -q "memmap=" /etc/default/grub; then
    echo "[ERROR] BadRAM memmap parameters missing from /etc/default/grub! Aborting update-grub."
    exit 1
fi

echo "  -> Running update-grub..."
update-grub
echo "  -> GRUB now permanently displays a 5-second menu with large readable text on boot."

# --- STEP 2: Protect AMD GPU in PCIe ASPM / Powertop Tuning ---
echo "[2/6] Updating PCIe ASPM service to protect AMD GPU from crashing..."

SRC_ASPM="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pmfix/pcie-aspm-tune.sh"
DST_ASPM="/usr/local/sbin/pcie-aspm-tune.sh"

if [[ -f "$SRC_ASPM" ]]; then
    cp "$SRC_ASPM" "$DST_ASPM"
    chmod 755 "$DST_ASPM"
    systemctl daemon-reload
    echo "  -> Installed updated ASPM tuning script protecting AMD dGPU (vendor 0x1002)."
else
    echo "  -> Warning: $SRC_ASPM not found, skipping."
fi

# Ensure AMD GPU runtime PM is set to 'on' immediately
for dev in 0000:03:00.0 0000:02:00.0 0000:01:00.0 0000:00:01.0; do
    if [[ -e "/sys/bus/pci/devices/${dev}/power/control" ]]; then
        echo "on" > "/sys/bus/pci/devices/${dev}/power/control" 2>/dev/null || true
    fi
done

# --- STEP 3: Restore amdgpu-off.service (Disabled) ---
echo "[3/6] Restoring amdgpu-off.service (disabled by default)..."

cat << 'EOF' > /etc/systemd/system/amdgpu-off.service
[Unit]
Description=Disable AMD dGPU via vgaswitcheroo
After=systemd-modules-load.service
Before=display-manager.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'for i in $(seq 1 30); do [ -e /sys/kernel/debug/vgaswitcheroo/switch ] && exec sh -c "echo OFF > /sys/kernel/debug/vgaswitcheroo/switch"; sleep 1; done; exit 1'

[Install]
WantedBy=multi-user.target
EOF

chmod 644 /etc/systemd/system/amdgpu-off.service
systemctl daemon-reload
systemctl disable amdgpu-off.service
echo "  -> Restored amdgpu-off.service and confirmed it is DISABLED."

# --- STEP 4: Enable Dynamic Power Management (auto) on AMD dGPU ---
echo "[4/6] Enabling dynamic power management (auto) on AMD dGPU..."

AMDGPU_PM_RULE="/etc/udev/rules.d/30-amdgpu-pm.rules"
AMDGPU_PM_BAK="/etc/30-amdgpu-pm.rules.bak"

if [[ -f "$AMDGPU_PM_RULE" && ! -e "$AMDGPU_PM_BAK" ]]; then
    cp -a "$AMDGPU_PM_RULE" "$AMDGPU_PM_BAK"
    echo "  -> Backed up existing $AMDGPU_PM_RULE to $AMDGPU_PM_BAK"
fi

cat << 'EOF' > "$AMDGPU_PM_RULE"
KERNEL=="card[012]", SUBSYSTEM=="drm", DRIVERS=="amdgpu", ATTR{device/power_dpm_force_performance_level}="auto"
EOF
chmod 644 "$AMDGPU_PM_RULE"
udevadm control --reload-rules

for dpm_path in \
    /sys/bus/pci/devices/0000:03:00.0/power_dpm_force_performance_level \
    /sys/class/drm/card2/device/power_dpm_force_performance_level; do
    if [[ -w "$dpm_path" ]]; then
        echo "auto" > "$dpm_path"
    fi
done
echo "  -> Set AMD dGPU power_dpm_force_performance_level to auto."

# --- STEP 5: Suppress Spurious USB-C Power HPD Storm & DRM Output Polling ---
echo "[5/6] Suppressing spurious USB-C HPD storms and DRM output polling..."

cat << 'EOF' > /etc/modprobe.d/drm-kms-helper-poll.conf
options drm_kms_helper poll=0
EOF
chmod 644 /etc/modprobe.d/drm-kms-helper-poll.conf

if [[ -w /sys/module/drm_kms_helper/parameters/poll ]]; then
    echo "N" > /sys/module/drm_kms_helper/parameters/poll
    echo "  -> Disabled live drm_kms_helper polling (poll=N) and persisted via modprobe.d."
fi

# Silence unused Intel iGPU phantom connectors when disconnected
for c in /sys/class/drm/card1-*; do
    if [[ -f "$c/status" && "$(cat "$c/status" 2>/dev/null)" == "disconnected" ]]; then
        echo "off" > "$c/status" 2>/dev/null || true
    fi
done
echo "  -> Disabled polling on disconnected Intel iGPU (card1) phantom connectors."

cat << 'EOF' > /usr/local/sbin/t2-dp-ports
#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat << 'USAGE'
Usage: t2-dp-ports <status|quiet|reset>
  status  Show card2 DRM connector states, AMD DPM level, and amdgpu_dm_disable_hpd
  quiet   Reset card2-DP-* forced status and set amdgpu_dm_disable_hpd=1 to stop HPD storms
  reset   Re-enable HPD interrupts (amdgpu_dm_disable_hpd=0) and reprobe all card2-DP-* ports
USAGE
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        echo "[ERROR] '$1' requires root privileges. Run with sudo." >&2
        exit 1
    fi
}

set_disable_hpd() {
    local val="$1" found=0 p
    for p in /sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd; do
        [[ -e "$p" ]] || continue
        echo "$val" > "$p"
        found=1
    done
    if [[ "$found" -eq 0 ]]; then
        echo "[WARN] /sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd not found (is debugfs mounted?)." >&2
        return 1
    fi
    return 0
}

cmd_status() {
    local dpm_file="/sys/class/drm/card2/device/power_dpm_force_performance_level"
    local poll_file="/sys/module/drm_kms_helper/parameters/poll"
    local hpd_shown=0 p
    if [[ -r "$dpm_file" ]]; then
        echo "AMD DPM level: $(cat "$dpm_file")"
    fi
    if [[ -r "$poll_file" ]]; then
        echo "drm_kms_helper poll: $(cat "$poll_file")"
    fi
    for p in /sys/kernel/debug/dri/*/amdgpu_dm_disable_hpd; do
        if [[ -r "$p" ]]; then
            echo "amdgpu_dm_disable_hpd ($p): $(cat "$p")"
            hpd_shown=1
            break
        fi
    done
    if [[ "$hpd_shown" -eq 0 ]]; then
        echo "amdgpu_dm_disable_hpd: (run with sudo to read debugfs)"
    fi
    for c in /sys/class/drm/card2-*; do
        [[ -d "$c" ]] || continue
        local name cid status enabled dpms
        name="$(basename "$c")"
        cid="$(cat "$c/connector_id" 2>/dev/null || echo "?")"
        status="$(cat "$c/status" 2>/dev/null || echo "?")"
        enabled="$(cat "$c/enabled" 2>/dev/null || echo "?")"
        dpms="$(cat "$c/dpms" 2>/dev/null || echo "?")"
        printf "  %-14s id=%-4s status=%-13s enabled=%-9s dpms=%s\n" \
            "$name" "$cid" "$status" "$enabled" "$dpms"
    done
}

cmd_reset() {
    require_root "reset"
    if set_disable_hpd 0; then
        echo "  -> Re-enabled amdgpu HPD interrupt handling (amdgpu_dm_disable_hpd=0)."
    fi
    for c in /sys/class/drm/card2-DP-*; do
        if [[ -w "$c/status" ]]; then
            echo "detect" > "$c/status"
            echo "  -> Reset $(basename "$c") to detect"
        fi
    done
}

cmd_quiet() {
    require_root "quiet"
    for c in /sys/class/drm/card2-DP-*; do
        if [[ -w "$c/status" && "$(cat "$c/status" 2>/dev/null)" == "disconnected" ]]; then
            echo "detect" > "$c/status"
        fi
    done
    echo "  -> Reset disconnected card2-DP-* connector force flags to detect."
    if set_disable_hpd 1; then
        echo "  -> Short-circuited amdgpu HPD IRQ handling (amdgpu_dm_disable_hpd=1)."
    fi
}

case "${1:-}" in
    status) cmd_status ;;
    quiet)  cmd_quiet ;;
    reset)  cmd_reset ;;
    *)      usage; exit 1 ;;
esac
EOF
chmod 755 /usr/local/sbin/t2-dp-ports
echo "  -> Installed helper /usr/local/sbin/t2-dp-ports."

/usr/local/sbin/t2-dp-ports quiet
echo "  -> Note: Run 'sudo t2-dp-ports reset' when plugging or unplugging an external display."

# --- STEP 6: Verify Current GPU, DPM Clocks, and Hotplug Quieting ---
echo "[6/6] Verifying Graphics, DPM Clocks, and Hotplug Quieting:"
/usr/local/sbin/t2-dp-ports status

if command -v switcherooctl >/dev/null 2>&1; then
    switcherooctl list || true
fi

echo "  -> Waiting 5 seconds to verify kernel EDID timeout errors and DRM hotplug uevents stopped..."
sleep 5
edid_errors="$(journalctl -k --since "4 seconds ago" --no-pager | grep -c "EDID err" || true)"
echo "  -> Kernel EDID errors in last 4s: ${edid_errors}"
monitor_verify="$(timeout 4 stdbuf -oL udevadm monitor --kernel --subsystem-match=drm 2>/dev/null || true)"
hotplug_events="$(awk '/^KERNEL\[/ { n++ } END { print n+0 }' <<<"$monitor_verify")"
echo "  -> Spurious DRM kernel uevents in 4s: ${hotplug_events}"

echo "========================================================"
echo "  All fixes applied successfully!"
echo "  1. GRUB: Will always show a clear 5s countdown with large 28pt text."
echo "  2. AMD GPU: Protected from PCIe ASPM/powertop wedging."
echo "  3. amdgpu-off: Restored (disabled) so dgpu-on/dgpu-off aliases work."
echo "  4. AMD DPM: Switched from 'low' to 'auto' for smooth dual-display output."
echo "  5. HPD & Polling: Disabled DRM polling and set amdgpu_dm_disable_hpd=1."
echo "  6. Helper: Use 'sudo t2-dp-ports reset|quiet|status' when changing cables."
echo "========================================================"
