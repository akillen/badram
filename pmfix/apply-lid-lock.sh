#!/usr/bin/env bash
# ==============================================================================
# Apple T2 MacBook Pro (MacBookPro16,1) Lid-Close Lock Configuration Script
# Configures systemd-logind via /etc/systemd/logind.conf.d/lid-lock.conf so
# closing the laptop lid locks the screen instead of suspending (Solution 2).
# Uses `systemctl reload systemd-logind` (non-disruptive) instead of `restart`.
# ==============================================================================
set -euo pipefail

LIVE_SYSTEMD_DIR="/etc/systemd"
SYSTEMD_DIR="${LIVE_SYSTEMD_DIR}"
TEST_MODE=0
ACTION="apply"
TEST_DIR=""
TMP_LOGIND_CONF=""

cleanup() {
    if [[ -n "${TMP_LOGIND_CONF}" && -f "${TMP_LOGIND_CONF}" ]]; then
        rm -f "${TMP_LOGIND_CONF}"
    fi
}
trap cleanup EXIT

usage() {
    cat <<EOF
Usage:
  sudo bash $0
  sudo bash $0 --revert
  bash $0 --test-dir <temp-systemd-dir> [--revert]
  bash $0 -h | --help

Options:
  --revert           Back up and remove lid-lock.conf, then reload systemd-logind.
  --test-dir <dir>   Dry-run target directory replacing /etc/systemd (non-root
                     allowed; skips systemctl reload and live status checks).
  -h, --help         Show this help message.
EOF
}

write_expected_conf() {
    cat <<'EOF'
[Login]
HandleLidSwitch=lock
HandleLidSwitchExternalPower=lock
HandleLidSwitchDocked=ignore
EOF
}

make_backup_path() {
    local base="${SYSTEMD_DIR}/lid-lock.conf.bak.$(date +%Y%m%d_%H%M%S)"
    local candidate="${base}"
    local suffix=1

    while [[ -e "${candidate}" || -L "${candidate}" ]]; do
        candidate="${base}.${suffix}"
        suffix=$((suffix + 1))
    done
    printf '%s\n' "${candidate}"
}

reload_logind() {
    if [[ "${TEST_MODE}" -eq 1 ]]; then
        echo "[+] [TEST MODE] Skipping systemctl reload systemd-logind."
        return 0
    fi
    echo "[+] Reloading systemd-logind (non-disruptive Type=notify-reload)..."
    systemctl reload systemd-logind
}

verify_lid_lock_conf() {
    local conf_file="$1"
    local expected_file="$2"
    local perms=""

    if [[ ! -f "${conf_file}" || -L "${conf_file}" ]]; then
        echo "[ERROR] Expected regular config file at ${conf_file}" >&2
        return 1
    fi
    perms="$(stat -c '%a' "${conf_file}")"
    if [[ "${perms}" != "644" ]]; then
        echo "[ERROR] Expected mode 644 on ${conf_file}, found ${perms}" >&2
        return 1
    fi
    if ! cmp -s "${expected_file}" "${conf_file}"; then
        echo "[ERROR] Content mismatch in ${conf_file}" >&2
        return 1
    fi
}

verify_live_logind() {
    local expect_present="$1"
    local conf_file="$2"

    if [[ "${TEST_MODE}" -eq 1 ]]; then
        return 0
    fi

    if command -v systemd-analyze >/dev/null 2>&1; then
        echo "--- systemd-analyze cat-config systemd/logind.conf (tail) ---"
        local cat_cfg=""
        cat_cfg="$(systemd-analyze cat-config systemd/logind.conf)"
        printf '%s\n' "${cat_cfg}" | tail -n 20
        if [[ "${expect_present}" -eq 1 ]]; then
            if ! printf '%s\n' "${cat_cfg}" | grep -qF "lid-lock.conf" || \
               ! printf '%s\n' "${cat_cfg}" | grep -qF "HandleLidSwitch=lock"; then
                echo "[ERROR] systemd-analyze did not report active ${conf_file} settings" >&2
                return 1
            fi
        else
            if printf '%s\n' "${cat_cfg}" | grep -qF "lid-lock.conf"; then
                echo "[ERROR] systemd-analyze still reports removed ${conf_file}" >&2
                return 1
            fi
        fi
    fi

    echo "--- systemctl status systemd-logind ---"
    systemctl status systemd-logind --no-pager
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --revert)
            ACTION="revert"
            shift
            ;;
        --test-dir)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "[ERROR] --test-dir requires a directory argument." >&2
                usage >&2
                exit 1
            fi
            if [[ "${TEST_MODE}" -eq 1 ]]; then
                echo "[ERROR] --test-dir cannot be specified multiple times." >&2
                exit 1
            fi
            TEST_MODE=1
            TEST_DIR="$2"
            shift 2
            ;;
        *)
            echo "[ERROR] Unknown argument: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if [[ "${TEST_MODE}" -eq 1 ]]; then
    LIVE_SYSTEMD_REAL="$(readlink -f "${LIVE_SYSTEMD_DIR}")"
    if [[ -e "${TEST_DIR}" || -L "${TEST_DIR}" ]]; then
        if [[ ! -d "${TEST_DIR}" ]]; then
            echo "[ERROR] --test-dir target exists and is not a directory: ${TEST_DIR}" >&2
            exit 1
        fi
        TEST_DIR_REAL="$(readlink -f "${TEST_DIR}")"
    else
        TEST_DIR_REAL="$(readlink -m "${TEST_DIR}")"
    fi

    if [[ "${TEST_DIR_REAL}" == "${LIVE_SYSTEMD_REAL}" || "${TEST_DIR_REAL}" == "${LIVE_SYSTEMD_REAL}/"* ]]; then
        echo "[ERROR] --test-dir cannot target live ${LIVE_SYSTEMD_DIR}: ${TEST_DIR}" >&2
        exit 1
    fi

    if [[ ! -d "${TEST_DIR}" ]]; then
        mkdir -p "${TEST_DIR}"
        TEST_DIR_REAL="$(readlink -f "${TEST_DIR}")"
        if [[ "${TEST_DIR_REAL}" == "${LIVE_SYSTEMD_REAL}" || "${TEST_DIR_REAL}" == "${LIVE_SYSTEMD_REAL}/"* ]]; then
            echo "[ERROR] --test-dir resolved inside live ${LIVE_SYSTEMD_DIR}: ${TEST_DIR}" >&2
            exit 1
        fi
    fi

    SYSTEMD_DIR="${TEST_DIR_REAL}"
fi

if [[ "${TEST_MODE}" -eq 0 && "${EUID}" -ne 0 ]]; then
    if [[ "${ACTION}" == "revert" ]]; then
        echo "Please run as root: sudo bash $0 --revert" >&2
    else
        echo "Please run as root: sudo bash $0" >&2
    fi
    exit 1
fi

LOGIND_CONF_DIR="${SYSTEMD_DIR}/logind.conf.d"
LOGIND_CONF_FILE="${LOGIND_CONF_DIR}/lid-lock.conf"

if [[ "${ACTION}" == "revert" ]]; then
    if [[ "${TEST_MODE}" -eq 1 ]]; then
        echo "[+] [TEST MODE] Reverting lid-lock drop-in under ${SYSTEMD_DIR}..."
    else
        echo "[+] Reverting lid-lock drop-in (${LOGIND_CONF_FILE})..."
    fi

    if [[ -e "${LOGIND_CONF_FILE}" || -L "${LOGIND_CONF_FILE}" ]]; then
        BAK_FILE="$(make_backup_path)"
        cp -a "${LOGIND_CONF_FILE}" "${BAK_FILE}"
        echo "  -> Backed up ${LOGIND_CONF_FILE} to ${BAK_FILE}"
        rm -f "${LOGIND_CONF_FILE}"
        echo "  -> Removed ${LOGIND_CONF_FILE}"
    else
        echo "  -> ${LOGIND_CONF_FILE} is not present; nothing to remove."
    fi

    reload_logind

    if [[ -e "${LOGIND_CONF_FILE}" || -L "${LOGIND_CONF_FILE}" ]]; then
        echo "[ERROR] Failed to remove ${LOGIND_CONF_FILE}" >&2
        exit 1
    fi

    verify_live_logind 0 "${LOGIND_CONF_FILE}"
    echo "[+] Done! Lid-close lock override removed."
    exit 0
fi

if [[ "${TEST_MODE}" -eq 1 ]]; then
    echo "[+] [TEST MODE] Configuring lid-lock drop-in under ${SYSTEMD_DIR}..."
else
    echo "[+] Configuring persistent lid-close lock (${LOGIND_CONF_FILE})..."
fi

mkdir -p "${LOGIND_CONF_DIR}"
TMP_LOGIND_CONF="$(mktemp)"
write_expected_conf > "${TMP_LOGIND_CONF}"

if [[ -f "${LOGIND_CONF_FILE}" && ! -L "${LOGIND_CONF_FILE}" ]] && cmp -s "${TMP_LOGIND_CONF}" "${LOGIND_CONF_FILE}"; then
    chmod 0644 "${LOGIND_CONF_FILE}"
    echo "  -> ${LOGIND_CONF_FILE} is already up to date (mode 0644)."
else
    if [[ -e "${LOGIND_CONF_FILE}" || -L "${LOGIND_CONF_FILE}" ]]; then
        BAK_FILE="$(make_backup_path)"
        cp -a "${LOGIND_CONF_FILE}" "${BAK_FILE}"
        echo "  -> Backed up existing ${LOGIND_CONF_FILE} to ${BAK_FILE}"
    fi
    install -m 0644 "${TMP_LOGIND_CONF}" "${LOGIND_CONF_FILE}"
    echo "  -> Installed ${LOGIND_CONF_FILE} (mode 0644)."
fi

reload_logind

echo "[+] Verifying generated configuration:"
verify_lid_lock_conf "${LOGIND_CONF_FILE}" "${TMP_LOGIND_CONF}"
rm -f "${TMP_LOGIND_CONF}"
TMP_LOGIND_CONF=""

echo "--- ${LOGIND_CONF_FILE} ---"
cat "${LOGIND_CONF_FILE}"

verify_live_logind 1 "${LOGIND_CONF_FILE}"
echo "[+] Done! Closing the lid will now lock the screen instead of suspending."
