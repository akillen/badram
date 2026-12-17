#!/usr/bin/env bash
# ==============================================================================
# Apple T2 MacBook Pro (MacBookPro16,1) Touchpad & DWT Quirk Installer
# Configures /etc/libinput/local-overrides.quirks and GNOME touchpad settings.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_QUIRKS="${SCRIPT_DIR}/local-overrides.quirks"

REVERT=false
RESET_GNOME=false
NO_APT=false
TEST_DIR=""

usage() {
    cat <<'EOF'
Usage: apply-touchpad-fix.sh [OPTIONS]

Install libinput quirks (/etc/libinput/local-overrides.quirks), ensure
libinput-tools is installed, and configure GNOME Wayland touchpad gsettings
for MacBookPro16,1 (with keyd Disable-While-Typing support).

Options:
  --revert          Remove installed local-overrides.quirks and print rollback commands
  --reset-gnome     With --revert, also run gsettings reset on modified touchpad keys
  --no-apt          Skip checking/installing libinput-tools via apt-get
  --test-dir <dir>  Install/revert under <dir>/etc/libinput without root, apt,
                    gsettings, or live /dev/input probes (for dry-run testing)
  -h, --help        Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --revert)
            REVERT=true
            shift
            ;;
        --reset-gnome)
            RESET_GNOME=true
            shift
            ;;
        --no-apt)
            NO_APT=true
            shift
            ;;
        --test-dir)
            if [[ $# -lt 2 || -z "$2" ]]; then
                echo "Error: --test-dir requires a directory argument." >&2
                exit 1
            fi
            TEST_DIR="$2"
            shift 2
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

if [[ "${RESET_GNOME}" == true && "${REVERT}" == false ]]; then
    echo "Error: --reset-gnome can only be used together with --revert." >&2
    exit 1
fi

if [[ -z "${TEST_DIR}" && "${EUID}" -ne 0 ]]; then
    echo "Please run as root: sudo bash $0 $*" >&2
    exit 1
fi

if [[ ! -f "${SOURCE_QUIRKS}" ]]; then
    echo "Error: Source quirks file not found: ${SOURCE_QUIRKS}" >&2
    exit 1
fi

PREFIX="${TEST_DIR%/}"
TARGET_DIR="${PREFIX}/etc/libinput"
TARGET_FILE="${TARGET_DIR}/local-overrides.quirks"

# Run gsettings as the invoking desktop user (when invoked via sudo) or current user.
run_user_gsettings() {
    local target_user="${SUDO_USER:-}"
    local target_uid=""
    local bus_socket=""

    if [[ -n "${target_user}" && "${target_user}" != "root" ]]; then
        target_uid="$(id -u "${target_user}")"
        bus_socket="/run/user/${target_uid}/bus"
        if [[ ! -S "${bus_socket}" ]]; then
            echo "[!] Warning: No active user D-Bus socket at ${bus_socket}; skipping gsettings $*." >&2
            return 0
        fi
        sudo -u "${target_user}" DBUS_SESSION_BUS_ADDRESS="unix:path=${bus_socket}" gsettings "$@"
    elif [[ "${EUID}" -ne 0 ]]; then
        gsettings "$@"
    else
        echo "[!] Warning: SUDO_USER is not set (running directly as root); skipping gsettings $*." >&2
        return 0
    fi
}

print_gnome_reset_commands() {
    cat <<'EOF'
To manually reset GNOME touchpad settings to defaults (run as your desktop user, without sudo):
  gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag
  gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag-lock
  gsettings reset org.gnome.desktop.peripherals.touchpad click-method
  # Optional (if you also want to reset tap-to-click / disable-while-typing):
  # gsettings reset org.gnome.desktop.peripherals.touchpad tap-to-click
  # gsettings reset org.gnome.desktop.peripherals.touchpad disable-while-typing
EOF
}

find_input_event_node() {
    local mode="$1"
    [[ -r /proc/bus/input/devices ]] || return 0

    awk -v mode="$mode" '
        BEGIN { RS = ""; FS = "\n" }
        {
            name = ""; vendor = ""; product = ""; handlers = ""; has_abs = 0
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^N: Name=/) {
                    name = $i
                } else if ($i ~ /^I: /) {
                    if ($i ~ /Vendor=05ac/) vendor = "05ac"
                    if ($i ~ /Product=0340/) product = "0340"
                } else if ($i ~ /^H: Handlers=/) {
                    handlers = $i
                } else if ($i ~ /^B: ABS=/) {
                    has_abs = 1
                }
            }
            matched = 0
            if (mode == "keyd" && index(name, "\"keyd virtual keyboard\"") > 0) {
                matched = 1
            } else if (mode == "touchpad" && vendor == "05ac" && product == "0340" && (handlers ~ /mouse/ || has_abs == 1)) {
                matched = 1
            }
            if (matched) {
                if (match(handlers, /event[0-9]+/)) {
                    print substr(handlers, RSTART, RLENGTH)
                    exit
                }
            }
        }
    ' /proc/bus/input/devices
}

if [[ "${REVERT}" == true ]]; then
    echo "[+] Reverting libinput quirks (${TARGET_FILE})..."
    if [[ -e "${TARGET_FILE}" ]]; then
        if ! cmp -s "${SOURCE_QUIRKS}" "${TARGET_FILE}"; then
            backup_file="${TARGET_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
            cp -a "${TARGET_FILE}" "${backup_file}"
            echo "  Backed up modified quirks file to: ${backup_file}"
        fi
        rm -f "${TARGET_FILE}"
        echo "  Removed: ${TARGET_FILE}"
    else
        echo "  Already absent: ${TARGET_FILE}"
    fi

    shopt -s nullglob
    existing_backups=("${TARGET_FILE}.bak."*)
    shopt -u nullglob
    if [[ ${#existing_backups[@]} -gt 0 ]]; then
        echo "  Existing backup(s) retained in ${TARGET_DIR}:"
        for bak in "${existing_backups[@]}"; do
            echo "    - ${bak}"
        done
    fi

    if [[ "${RESET_GNOME}" == true ]]; then
        if [[ -n "${TEST_DIR}" ]]; then
            echo "[i] --test-dir mode: skipping live gsettings reset."
        elif command -v gsettings >/dev/null 2>&1; then
            echo "[+] Resetting GNOME touchpad settings (tap-and-drag, tap-and-drag-lock, click-method)..."
            run_user_gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag
            run_user_gsettings reset org.gnome.desktop.peripherals.touchpad tap-and-drag-lock
            run_user_gsettings reset org.gnome.desktop.peripherals.touchpad click-method
        else
            echo "[!] Warning: gsettings not found; skipping GNOME reset." >&2
        fi
    else
        print_gnome_reset_commands
    fi

    echo "[!] Reminder: Log out and log back in (or reboot) so GNOME Shell / Mutter reloads libinput quirks."
    exit 0
fi

echo "[+] 1. Installing libinput quirks to ${TARGET_FILE}..."
install -d -m 755 "${TARGET_DIR}"

if [[ -f "${TARGET_FILE}" ]]; then
    if cmp -s "${SOURCE_QUIRKS}" "${TARGET_FILE}"; then
        echo "  Existing ${TARGET_FILE} already matches repository config (no backup needed)."
    else
        backup_file="${TARGET_FILE}.bak.$(date +%Y%m%d-%H%M%S)"
        cp -a "${TARGET_FILE}" "${backup_file}"
        echo "  Backed up differing existing file to: ${backup_file}"
        install -m 644 "${SOURCE_QUIRKS}" "${TARGET_FILE}"
        echo "  Installed updated ${TARGET_FILE}."
    fi
else
    install -m 644 "${SOURCE_QUIRKS}" "${TARGET_FILE}"
    echo "  Installed ${TARGET_FILE}."
fi

if [[ -n "${TEST_DIR}" ]]; then
    echo "[i] --test-dir mode (${TEST_DIR}): skipping apt, gsettings, and live libinput probes."
    echo "[!] Reminder: On a live system, log out and log back in (or reboot) so GNOME Shell / Mutter reloads libinput quirks."
    exit 0
fi

if [[ "${NO_APT}" == false ]]; then
    echo "[+] 2. Checking libinput-tools package..."
    if dpkg -s libinput-tools >/dev/null 2>&1; then
        echo "  libinput-tools is already installed."
    else
        echo "  Installing libinput-tools..."
        apt-get install -y libinput-tools || (apt-get update && apt-get install -y libinput-tools)
    fi
else
    echo "[i] 2. Skipping libinput-tools check (--no-apt)."
fi

echo "[+] 3. Applying GNOME touchpad settings..."
if command -v gsettings >/dev/null 2>&1; then
    run_user_gsettings set org.gnome.desktop.peripherals.touchpad tap-to-click true
    run_user_gsettings set org.gnome.desktop.peripherals.touchpad tap-and-drag false
    run_user_gsettings set org.gnome.desktop.peripherals.touchpad tap-and-drag-lock false
    run_user_gsettings set org.gnome.desktop.peripherals.touchpad disable-while-typing true
    run_user_gsettings set org.gnome.desktop.peripherals.touchpad click-method 'fingers'
else
    echo "[!] Warning: gsettings not found; skipping GNOME touchpad configuration." >&2
fi

echo "[+] 4. Verifying active libinput quirks for detected devices..."
if command -v libinput >/dev/null 2>&1; then
    keyd_event="$(find_input_event_node "keyd" || true)"
    tp_event="$(find_input_event_node "touchpad" || true)"

    if [[ -n "${keyd_event}" && -e "/dev/input/${keyd_event}" ]]; then
        echo "  [keyd virtual keyboard -> /dev/input/${keyd_event}]"
        libinput quirks list "/dev/input/${keyd_event}" | sed 's/^/    /'
    else
        echo "  [!] Could not auto-detect 'keyd virtual keyboard' in /proc/bus/input/devices."
    fi

    if [[ -n "${tp_event}" && -e "/dev/input/${tp_event}" ]]; then
        echo "  [Apple Internal Trackpad 05ac:0340 -> /dev/input/${tp_event}]"
        libinput quirks list "/dev/input/${tp_event}" | sed 's/^/    /'
    else
        echo "  [!] Could not auto-detect 05ac:0340 touchpad in /proc/bus/input/devices."
    fi
else
    echo "  [!] 'libinput' CLI not installed; skipping live quirks probe."
fi

echo
echo "[!] IMPORTANT: Log out and log back in (or reboot) now so GNOME Shell / Mutter"
echo "    reloads /etc/libinput/local-overrides.quirks into the active Wayland session."
