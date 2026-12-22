#!/usr/bin/env bash
# ==============================================================================
# revert-fan-fix.sh - Cleanly uninstall T2 fan control and restore Apple SMC auto
# ==============================================================================
set -euo pipefail

DST_DAEMON="/usr/local/sbin/t2-fan-control"
DST_CLI="/usr/local/bin/t2-fan"
DST_CONF="/etc/t2-fan-control.conf"
DST_SERVICE="/etc/systemd/system/t2-fan-control.service"
DST_MODPROBE="/etc/modprobe.d/macsmc-fan.conf"
PARAM_FILE="/sys/module/macsmc_hwmon/parameters/fan_control"
SERVICE_NAME="t2-fan-control.service"

usage() {
    cat <<'EOF'
Usage: revert-fan-fix.sh

Stop and disable t2-fan-control.service, release fans back to Apple SMC
firmware control, disable macsmc_hwmon fan_control, and remove installed files.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
    echo "Please run as root: sudo bash $0 $*" >&2
    exit 1
fi

echo "=== Reverting Apple T2 Fan & Thermal Control ==="

# 1. Stop and disable systemd service if present
if systemctl list-unit-files "${SERVICE_NAME}" --no-legend 2>/dev/null | grep -q "${SERVICE_NAME}"; then
    systemctl stop "${SERVICE_NAME}" 2>/dev/null || true
    systemctl disable "${SERVICE_NAME}" 2>/dev/null || true
fi

# 2. Explicitly release fans to Apple SMC firmware control (fan*_target=0)
if [[ -x "${DST_DAEMON}" ]]; then
    "${DST_DAEMON}" --release || true
fi

for hw in /sys/class/hwmon/hwmon*; do
    if [[ "$(cat "${hw}/name" 2>/dev/null || true)" == "macsmc_hwmon" ]]; then
        for tgt in "${hw}"/fan*_target; do
            if [[ -w "${tgt}" ]]; then
                echo 0 > "${tgt}" || true
            fi
        done
    fi
done

# 3. Restore macsmc_hwmon fan_control kernel parameter to N
if [[ -w "${PARAM_FILE}" ]]; then
    echo N > "${PARAM_FILE}" || true
fi

# 4. Remove installed unit, modprobe config, binaries, and back up config before removal
rm -f "${DST_SERVICE}" "${DST_MODPROBE}" "${DST_DAEMON}" "${DST_CLI}"

if [[ -f "${DST_CONF}" ]]; then
    cp -a "${DST_CONF}" "${DST_CONF}.bak"
    rm -f "${DST_CONF}"
    echo "Backed up ${DST_CONF} to ${DST_CONF}.bak and removed active config."
fi

systemctl daemon-reload

echo
echo "=== Verification (Apple SMC auto mode restored) ==="
echo "fan_control parameter: $(cat "${PARAM_FILE}" 2>/dev/null || echo unavailable)"
for hw in /sys/class/hwmon/hwmon*; do
    if [[ "$(cat "${hw}/name" 2>/dev/null || true)" == "macsmc_hwmon" ]]; then
        for f in "${hw}"/fan*_input "${hw}"/fan*_target; do
            [[ -e "$f" ]] && printf "  %s: %s\n" "$(basename "$f")" "$(cat "$f" 2>/dev/null || echo unavailable)"
        done
    fi
done
echo "=== Revert complete ==="
