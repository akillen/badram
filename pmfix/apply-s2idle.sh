#!/usr/bin/env bash
# ==============================================================================
# Apple T2 MacBook Pro (MacBookPro16,1) s2idle Sleep Configuration Setup Script
# Switches Linux sleep default from ACPI S3 (deep) to Modern Standby (s2idle)
# while preserving all BadRAM memmap escapes and high-DPI GRUB menu settings.
# ==============================================================================
set -euo pipefail

MEM_SLEEP_FILE="/sys/power/mem_sleep"
SLEEP_CONF_DIR="/etc/systemd/sleep.conf.d"
SLEEP_CONF_FILE="${SLEEP_CONF_DIR}/10-s2idle.conf"
GRUB_FILE="/etc/default/grub"
GRUB_CFG="/boot/grub/grub.cfg"
GRUB_UPDATED=0
TMP_SLEEP_CONF=""

cleanup() {
    if [[ -n "${TMP_SLEEP_CONF}" && -f "${TMP_SLEEP_CONF}" ]]; then
        rm -f "${TMP_SLEEP_CONF}"
    fi
}
trap cleanup EXIT

usage() {
    cat <<EOF
Usage:
  sudo bash $0
  bash $0 --test-grub <temp-grub-copy>
EOF
}

require_python3() {
    if ! command -v python3 >/dev/null 2>&1; then
        echo "[ERROR] python3 is required for safe GRUB editing." >&2
        exit 1
    fi
}

_run_grub_python_edit() {
    local target_grub="$1"
    local mode="$2"
    python3 - "$target_grub" "$mode" <<'PY'
import pathlib
import re
import sys

grub_path = pathlib.Path(sys.argv[1])
mode = sys.argv[2]
text = grub_path.read_text(encoding="utf-8")
lines = text.splitlines(keepends=True)

match_indices = [i for i, ln in enumerate(lines) if ln.startswith("GRUB_CMDLINE_LINUX_DEFAULT=")]
if not match_indices:
    sys.stderr.write(f"[ERROR] GRUB_CMDLINE_LINUX_DEFAULT= not found in {grub_path}\n")
    sys.exit(2)
if len(match_indices) > 1:
    sys.stderr.write(f"[ERROR] Multiple GRUB_CMDLINE_LINUX_DEFAULT= lines found in {grub_path}\n")
    sys.exit(2)

idx = match_indices[0]
line = lines[idx]
m = (
    re.match(r"^(GRUB_CMDLINE_LINUX_DEFAULT=)(')([^']*)(')(\s*(?:#.*)?\r?\n?)$", line)
    or re.match(r'^(GRUB_CMDLINE_LINUX_DEFAULT=)(")((?:\\.|[^"\\])*)(")(\s*(?:#.*)?\r?\n?)$', line)
)
if not m:
    sys.stderr.write(f"[ERROR] Unsupported GRUB_CMDLINE_LINUX_DEFAULT syntax: {line!r}\n")
    sys.exit(2)

prefix, quote, inner, close_quote, suffix = m.groups()
tokens = inner.split()

if "mem_sleep_default=s2idle" in tokens:
    sys.exit(10)

if mode == "check":
    sys.exit(20)

if any(tok.startswith("mem_sleep_default=") for tok in tokens):
    parts = re.split(r"(\s+)", inner)
    seen_s2idle = False
    new_parts = []
    for tok in parts:
        if tok.startswith("mem_sleep_default="):
            if not seen_s2idle:
                new_parts.append("mem_sleep_default=s2idle")
                seen_s2idle = True
            elif new_parts and new_parts[-1].isspace():
                new_parts.pop()
        else:
            new_parts.append(tok)
    new_inner = "".join(new_parts).strip()
elif "pm_async=off" in tokens:
    new_inner = re.sub(
        r"(^|\s)(pm_async=off)(?=\s|$)",
        lambda match: f"{match.group(1)}{match.group(2)} mem_sleep_default=s2idle",
        inner,
        count=1,
    )
elif inner.strip():
    new_inner = f"{inner} mem_sleep_default=s2idle"
else:
    new_inner = "mem_sleep_default=s2idle"

lines[idx] = f"{prefix}{quote}{new_inner}{close_quote}{suffix}"
grub_path.write_text("".join(lines), encoding="utf-8")
PY
}

preflight_check_grub() {
    local target_grub="$1"
    python3 - "$target_grub" <<'PY'
import pathlib
import re
import sys

grub_path = pathlib.Path(sys.argv[1])
text = grub_path.read_text(encoding="utf-8")
lines = text.splitlines()

errors = []

cmdline_lines = [ln for ln in lines if ln.startswith("GRUB_CMDLINE_LINUX_DEFAULT=")]
if len(cmdline_lines) != 1:
    errors.append(f"Expected 1 active GRUB_CMDLINE_LINUX_DEFAULT= line, found {len(cmdline_lines)}")
else:
    cmdline_line = cmdline_lines[0]
    m = (
        re.match(r"^GRUB_CMDLINE_LINUX_DEFAULT='([^']*)'(?:\s*(?:#.*)?)?$", cmdline_line)
        or re.match(r'^GRUB_CMDLINE_LINUX_DEFAULT="((?:\\.|[^"\\])*)"(?:\s*(?:#.*)?)?$', cmdline_line)
    )
    if not m:
        errors.append(f"Invalid GRUB_CMDLINE_LINUX_DEFAULT syntax: {cmdline_line}")
    else:
        tokens = m.group(1).split()
        if "mem_sleep_default=s2idle" not in tokens:
            errors.append("Missing mem_sleep_default=s2idle in GRUB_CMDLINE_LINUX_DEFAULT")
        for addr in ("0x1c8000000", "0x31d000000", "0x345000000", "0x3c4000000", "0x408000000"):
            expected = f"memmap=48M\\${addr}"
            if expected not in tokens:
                errors.append(f"Missing escaped BadRAM parameter {expected} in GRUB_CMDLINE_LINUX_DEFAULT")

if not any(re.match(r'^GRUB_BADRAM=(["\']?)0x[0-9a-fA-F,x]+\1(?:\s*(?:#.*)?)?$', ln) for ln in lines):
    errors.append("Missing or empty GRUB_BADRAM=")

if not any(re.match(r'^GRUB_TIMEOUT_STYLE=(["\']?)menu\1(?:\s*(?:#.*)?)?$', ln) for ln in lines):
    errors.append("Missing GRUB_TIMEOUT_STYLE=menu")

if not any(re.match(r'^GRUB_TIMEOUT=(["\']?)5\1(?:\s*(?:#.*)?)?$', ln) for ln in lines):
    errors.append("Missing GRUB_TIMEOUT=5")

if not any(re.match(r'^GRUB_FONT=(["\']?)[^"\'\s]+\1(?:\s*(?:#.*)?)?$', ln) for ln in lines):
    errors.append("Missing or empty GRUB_FONT=")

if errors:
    sys.stderr.write(f"[ERROR] GRUB pre-flight safety check failed for {grub_path}:\n")
    for err in errors:
        sys.stderr.write(f"  - {err}\n")
    sys.exit(1)
PY
}

update_grub_file() {
    local target_grub="$1"
    local rc=0
    local backup_file=""

    _run_grub_python_edit "$target_grub" "check" || rc=$?
    case "$rc" in
        10)
            echo "  -> ${target_grub} already contains mem_sleep_default=s2idle; skipping edit."
            GRUB_UPDATED=0
            ;;
        20)
            backup_file="${target_grub}.bak.$(date +%Y%m%d_%H%M%S)"
            cp -a "$target_grub" "$backup_file"
            echo "  -> Backed up ${target_grub} to ${backup_file}"
            _run_grub_python_edit "$target_grub" "update"
            echo "  -> Inserted mem_sleep_default=s2idle into GRUB_CMDLINE_LINUX_DEFAULT."
            GRUB_UPDATED=1
            ;;
        *)
            return "$rc"
            ;;
    esac
}

verify_grub_cfg() {
    local cfg_path="$1"
    python3 - "$cfg_path" <<'PY'
import pathlib
import re
import sys

cfg_path = pathlib.Path(sys.argv[1])
if not cfg_path.is_file():
    sys.stderr.write(f"[ERROR] {cfg_path} does not exist.\n")
    sys.exit(1)

text = cfg_path.read_text(encoding="utf-8", errors="replace")
linux_lines = [ln for ln in text.splitlines() if re.match(r"^\s*linux\s", ln)]
if not linux_lines:
    sys.stderr.write(f"[ERROR] No linux boot entries found in {cfg_path}.\n")
    sys.exit(1)

addrs = ("0x1c8000000", "0x31d000000", "0x345000000", "0x3c4000000", "0x408000000")
matching = []
for ln in linux_lines:
    tokens = ln.split()
    has_s2idle = "mem_sleep_default=s2idle" in tokens
    has_all_memmap = all(
        (f"memmap=48M\\${a}" in tokens or f"memmap=48M${a}" in tokens)
        for a in addrs
    )
    if has_s2idle and has_all_memmap:
        matching.append(ln)

if not matching:
    sys.stderr.write(
        f"[ERROR] {cfg_path} is missing linux entries with both mem_sleep_default=s2idle and all 5 BadRAM memmap parameters.\n"
    )
    sys.exit(1)
PY
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if [[ "${1:-}" == "--test-grub" ]]; then
    if [[ $# -ne 2 || -z "${2:-}" ]]; then
        usage >&2
        exit 1
    fi
    TEST_GRUB_FILE="$2"
    if [[ ! -f "${TEST_GRUB_FILE}" ]]; then
        echo "[ERROR] Test GRUB file not found: ${TEST_GRUB_FILE}" >&2
        exit 1
    fi
    if [[ "$(readlink -f "${TEST_GRUB_FILE}")" == "$(readlink -f "${GRUB_FILE}")" ]]; then
        echo "[ERROR] --test-grub cannot target live ${GRUB_FILE}." >&2
        exit 1
    fi
    require_python3
    echo "[+] [TEST MODE] Testing GRUB update and pre-flight checks on ${TEST_GRUB_FILE}..."
    update_grub_file "${TEST_GRUB_FILE}"
    preflight_check_grub "${TEST_GRUB_FILE}"
    echo "[+] [TEST MODE] Pre-flight safety checks passed."
    grep '^GRUB_CMDLINE_LINUX_DEFAULT=' "${TEST_GRUB_FILE}"
    exit 0
fi

if [[ $# -gt 0 ]]; then
    echo "[ERROR] Unknown argument: $1" >&2
    usage >&2
    exit 1
fi

if [[ "${EUID}" -ne 0 ]]; then
    echo "Please run as root: sudo bash $0" >&2
    exit 1
fi

require_python3

echo "[+] 1. Setting live runtime sleep mode to s2idle (${MEM_SLEEP_FILE})..."
if [[ -w "${MEM_SLEEP_FILE}" ]]; then
    printf 's2idle\n' > "${MEM_SLEEP_FILE}"
    echo "  -> Current mem_sleep: $(cat "${MEM_SLEEP_FILE}")"
elif [[ -e "${MEM_SLEEP_FILE}" ]]; then
    echo "  -> Warning: ${MEM_SLEEP_FILE} exists but is not writable; skipping live update." >&2
else
    echo "  -> Warning: ${MEM_SLEEP_FILE} does not exist; skipping live update." >&2
fi

echo "[+] 2. Configuring persistent systemd sleep mode (${SLEEP_CONF_FILE})..."
mkdir -p "${SLEEP_CONF_DIR}"
TMP_SLEEP_CONF="$(mktemp)"
cat > "${TMP_SLEEP_CONF}" <<'EOF'
[Sleep]
MemorySleepMode=s2idle
EOF

if [[ -f "${SLEEP_CONF_FILE}" ]] && cmp -s "${TMP_SLEEP_CONF}" "${SLEEP_CONF_FILE}"; then
    chmod 0644 "${SLEEP_CONF_FILE}"
    echo "  -> ${SLEEP_CONF_FILE} is already up to date (mode 0644)."
else
    if [[ -e "${SLEEP_CONF_FILE}" ]]; then
        SLEEP_BAK="/etc/systemd/10-s2idle.conf.bak.$(date +%Y%m%d_%H%M%S)"
        cp -a "${SLEEP_CONF_FILE}" "${SLEEP_BAK}"
        echo "  -> Backed up existing ${SLEEP_CONF_FILE} to ${SLEEP_BAK}"
    fi
    install -m 0644 "${TMP_SLEEP_CONF}" "${SLEEP_CONF_FILE}"
    echo "  -> Installed ${SLEEP_CONF_FILE} (mode 0644)."
fi
rm -f "${TMP_SLEEP_CONF}"
TMP_SLEEP_CONF=""

echo "[+] 3. Updating ${GRUB_FILE} idempotently..."
update_grub_file "${GRUB_FILE}"
preflight_check_grub "${GRUB_FILE}"
echo "  -> Pre-flight BadRAM and GRUB menu safety checks passed."

if [[ "${GRUB_UPDATED}" -eq 1 ]]; then
    echo "[+] Running update-grub..."
    update-grub
elif ! verify_grub_cfg "${GRUB_CFG}" 2>/dev/null; then
    echo "[+] ${GRUB_CFG} is missing s2idle kernel argument; running update-grub..."
    update-grub
else
    echo "  -> ${GRUB_CFG} already contains mem_sleep_default=s2idle and BadRAM memmap arguments; skipping update-grub."
fi

verify_grub_cfg "${GRUB_CFG}"

echo "[+] 4. Live verification:"
echo "--- ${MEM_SLEEP_FILE} ---"
if [[ -r "${MEM_SLEEP_FILE}" ]]; then
    cat "${MEM_SLEEP_FILE}"
else
    echo "(not readable)"
fi
echo "--- ${SLEEP_CONF_FILE} ---"
cat "${SLEEP_CONF_FILE}"
echo "--- GRUB_CMDLINE_LINUX_DEFAULT (${GRUB_FILE}) ---"
grep '^GRUB_CMDLINE_LINUX_DEFAULT=' "${GRUB_FILE}"
echo "--- Matching linux lines (${GRUB_CFG}) ---"
grep -m 5 -E '^[[:space:]]*linux[[:space:]].*mem_sleep_default=s2idle([[:space:]]|$)' "${GRUB_CFG}"
echo "[+] Done! s2idle is active now and persisted across reboots."
