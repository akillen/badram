#!/usr/bin/env bash
# ==============================================================================
# Apple T2 MacBook Pro (MacBookPro16,1) Fan & Thermal Control Installer
# Installs macsmc_hwmon modprobe config, t2-fan-control daemon, t2-fan CLI,
# and t2-fan-control.service.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SRC_DAEMON="${SCRIPT_DIR}/t2-fan-control.py"
SRC_CLI="${SCRIPT_DIR}/t2-fan"
SRC_CONF="${SCRIPT_DIR}/t2-fan-control.conf"
SRC_SERVICE="${SCRIPT_DIR}/t2-fan-control.service"

DST_DAEMON="/usr/local/sbin/t2-fan-control"
DST_CLI="/usr/local/bin/t2-fan"
DST_CONF="/etc/t2-fan-control.conf"
DST_SERVICE="/etc/systemd/system/t2-fan-control.service"
DST_MODPROBE="/etc/modprobe.d/macsmc-fan.conf"
PARAM_FILE="/sys/module/macsmc_hwmon/parameters/fan_control"
SERVICE_NAME="t2-fan-control.service"

FORCE_CONFIG=false

usage() {
    cat <<'EOF'
Usage: apply-fan-fix.sh [OPTIONS]

Install and enable macsmc_hwmon-native fan & thermal control for MacBookPro16,1.

Options:
  --force-config   Overwrite existing /etc/t2-fan-control.conf (backs up first)
  -h, --help       Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --force-config)
            FORCE_CONFIG=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "${EUID}" -ne 0 ]]; then
    echo "Please run as root: sudo bash $0 $*" >&2
    exit 1
fi

for f in "${SRC_DAEMON}" "${SRC_CLI}" "${SRC_CONF}" "${SRC_SERVICE}"; do
    if [[ ! -f "$f" ]]; then
        echo "Error: Required source file missing: $f" >&2
        exit 1
    fi
done

echo "=== Installing Apple T2 Fan & Thermal Control ==="

# 1. Verify macsmc_hwmon is loaded
if [[ ! -d "/sys/module/macsmc_hwmon" ]]; then
    echo "Error: Kernel module 'macsmc_hwmon' is not loaded." >&2
    echo "Ensure you are booted into the linux-t2 kernel with Apple SMC hwmon support." >&2
    exit 1
fi

# 2. Persist fan_control=1 module option and enable immediately
echo "Configuring ${DST_MODPROBE} (options macsmc_hwmon fan_control=1)..."
install -d -m 0755 /etc/modprobe.d
cat > "${DST_MODPROBE}" <<'EOF'
# Allow userspace fan*_target control via macsmc_hwmon for t2-fan-control
options macsmc_hwmon fan_control=1
EOF
chmod 0644 "${DST_MODPROBE}"

if [[ -w "${PARAM_FILE}" ]]; then
    echo Y > "${PARAM_FILE}"
else
    echo "Warning: ${PARAM_FILE} is not writable; continuing." >&2
fi

# 3. Install / preserve configuration
if [[ -f "${DST_CONF}" ]]; then
    cp -a "${DST_CONF}" "${DST_CONF}.bak"
    echo "Backed up existing ${DST_CONF} to ${DST_CONF}.bak"
    if [[ "${FORCE_CONFIG}" == true ]]; then
        install -m 0644 "${SRC_CONF}" "${DST_CONF}"
        echo "Replaced ${DST_CONF} with default configuration (--force-config)."
    else
        echo "Preserving existing ${DST_CONF} (pass --force-config to overwrite)."
    fi
else
    install -m 0644 "${SRC_CONF}" "${DST_CONF}"
    echo "Installed default configuration to ${DST_CONF}."
fi

# 4. Install daemon, CLI helper, and systemd unit
install -d -m 0755 /usr/local/sbin /usr/local/bin /etc/systemd/system
install -m 0755 "${SRC_DAEMON}" "${DST_DAEMON}"
install -m 0755 "${SRC_CLI}" "${DST_CLI}"
install -m 0644 "${SRC_SERVICE}" "${DST_SERVICE}"

# 5. Reload systemd, enable and restart service
systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"
systemctl restart "${SERVICE_NAME}"

echo "Waiting 3 seconds for initial sensor poll and fan ramp..."
sleep 3

echo
"${DST_CLI}" status
echo
echo "=== Installation complete ==="
