#!/usr/bin/env bash
# macbook-rtc-sync.sh — Re-anchor the SMC RTC after NTP sync on T2 MacBooks.
#
# Root cause: MacBookPro15,1 (and other T2 MacBooks) have no CMOS RTC.
# The kernel's macsmc-rtc driver computes time as a free-running 32768 Hz
# SMC counter (CLKL) plus an offset (CLKO) stored only in volatile SMC/T2
# state. CLKO is lost on every power cycle, so the RTC boots at 1970-02-08
# and the kernel sets the system clock from it (hctosys); systemd-timesyncd
# then repairs the system clock over NTP, but never writes the RTC back.
# `hwclock --systohc` does work while powered — only persistence is lost.
#
# What install does (idempotent; safe to re-run):
#   * Writes /etc/systemd/system/rtc-sync-after-ntp.service: a oneshot
#     unit, After/Wants=time-sync.target, running
#     `hwclock --systohc --utc` once NTP has corrected the system clock.
#   * daemon-reload, enable + start it (no reboot needed).
# Uninstall disables and removes the unit; the RTC will again reset to
# 1970 on the next power cycle.
#
# sudo: uses SUDO_ASKPASS + `sudo -A` when an askpass helper is available
# (defaults to /usr/bin/ksshaskpass if present), plain `sudo` otherwise.
# A pre-existing unit is backed up to ~/macbook-rtc-sync-backup-<ts>/.
#
# Usage:  ./macbook-rtc-sync.sh [install|uninstall] [--dry-run] [--force]
set -euo pipefail

ACTION="install"
DRY_RUN=0
FORCE=0

usage() {
    sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
    echo
    echo "Usage: $0 [install|uninstall] [--dry-run] [--force]"
    echo "  install     (default) Install + enable rtc-sync-after-ntp.service"
    echo "  uninstall   Disable + remove rtc-sync-after-ntp.service"
    echo "  --dry-run   Detect + print planned actions, change nothing"
    echo "  --force     Bypass MacBook/T2 hardware checks"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        install|--install) ACTION="install" ;;
        uninstall|--uninstall) ACTION="uninstall" ;;
        --dry-run) DRY_RUN=1 ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

log()  { printf '[macbook-rtc-sync] %s\n' "$*"; }
warn() { printf '[macbook-rtc-sync] WARNING: %s\n' "$*" >&2; }
die()  { printf '[macbook-rtc-sync] ERROR: %s\n' "$*" >&2; exit 1; }

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

UNIT_NAME="rtc-sync-after-ntp.service"
UNIT_PATH="/etc/systemd/system/${UNIT_NAME}"
WANTS_LINK="/etc/systemd/system/time-sync.target.wants/${UNIT_NAME}"

# --- sudo via askpass (ksshaskpass) when available ---------------------------
if [[ -z "${SUDO_ASKPASS:-}" && -x /usr/bin/ksshaskpass ]]; then
    export SUDO_ASKPASS=/usr/bin/ksshaskpass
fi
run_sudo() {
    if [[ -n "${SUDO_ASKPASS:-}" && -x "${SUDO_ASKPASS}" ]]; then
        sudo -A "$@"
    else
        sudo "$@"
    fi
}

# --- detection / guards ------------------------------------------------------
[[ "$(uname -s)" == "Linux" ]] || die "Linux only"
need_cmd systemctl
need_cmd hwclock

if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "cachyos" && "${ID:-}" != "arch" && "${ID_LIKE:-}" != *arch* ]]; then
        warn "OS is '${ID:-unknown}', not CachyOS/Arch — continuing anyway"
    fi
fi

MODEL="$(hostnamectl 2>/dev/null | awk -F': ' '/Hardware Model/ {print $2}' || true)"
IS_T2_MAC=0
[[ "$MODEL" =~ ^MacBookPro1[3-6], ]] && IS_T2_MAC=1
if command -v lspci >/dev/null 2>&1 && lspci -nn 2>/dev/null | grep -qi '106b:1801'; then
    IS_T2_MAC=1   # T2 BCE bridge controller present
fi
if [[ -r /sys/class/rtc/rtc0/name ]] && grep -q 'macsmc-rtc' /sys/class/rtc/rtc0/name 2>/dev/null; then
    IS_T2_MAC=1   # RTC is the SMC driver, not a CMOS RTC
fi
if [[ $IS_T2_MAC -eq 0 && $FORCE -eq 0 ]]; then
    die "Hardware model '${MODEL:-unknown}' does not look like a T2 MacBook (no MacBookPro1[3-6], 106b:1801, or macsmc-rtc). Re-run with --force if you really mean it."
fi
log "Target: ${MODEL:-unknown} (T2/SMC RTC: $IS_T2_MAC)"
log "Action: $ACTION"

if [[ $DRY_RUN -eq 1 ]]; then
    if [[ "$ACTION" == "install" ]]; then
        log "DRY RUN — would: write $UNIT_PATH (hwclock --systohc --utc,"
        log "  After/Wants=time-sync.target); daemon-reload; enable --now $UNIT_NAME."
    else
        log "DRY RUN — would: disable --now $UNIT_NAME; remove $UNIT_PATH"
        log "  and $WANTS_LINK; daemon-reload. RTC resets to 1970 again on next power cycle."
    fi
    exit 0
fi

# --- helpers -----------------------------------------------------------------
BACKUP_DIR="$HOME/macbook-rtc-sync-backup-$(date +%Y%m%d-%H%M%S)"
backup_unit() {
    [[ -f "$UNIT_PATH" ]] || return 0
    mkdir -p "$BACKUP_DIR"
    run_sudo cp -a "$UNIT_PATH" "$BACKUP_DIR/${UNIT_NAME}"
    log "Backed up $UNIT_PATH -> $BACKUP_DIR/"
}

write_root_file() { # write_root_file <dest>  (content on stdin)
    run_sudo mkdir -p "$(dirname "$1")"
    run_sudo tee "$1" >/dev/null
}

# --- install -----------------------------------------------------------------
if [[ "$ACTION" == "install" ]]; then
    if ! systemctl is-active --quiet systemd-timesyncd.service; then
        warn "systemd-timesyncd is not active — time-sync.target may never trigger. Enable it first: systemctl enable --now systemd-timesyncd"
    fi

    backup_unit

    log "Writing $UNIT_PATH"
    HWCLOCK="$(command -v hwclock)"
    {
        echo "[Unit]"
        echo "Description=Sync hardware clock (SMC RTC) after NTP synchronization"
        echo "# macsmc-rtc on T2 Macs stores time as a volatile SMC CLKO offset;"
        echo "# it resets to 1970 on every power cycle. Re-anchor it once the"
        echo "# system clock has been corrected by systemd-timesyncd."
        echo "After=time-sync.target"
        echo "Wants=time-sync.target"
        echo
        echo "[Service]"
        echo "Type=oneshot"
        echo "ExecStart=${HWCLOCK} --systohc --utc"
        echo "RemainAfterExit=yes"
        echo
        echo "[Install]"
        echo "WantedBy=time-sync.target"
    } | write_root_file "$UNIT_PATH"

    run_sudo systemctl daemon-reload
    run_sudo systemctl enable --now "$UNIT_NAME"

    log "Verification:"
    systemctl is-enabled "$UNIT_NAME" || true
    systemctl status "$UNIT_NAME" --no-pager || true
    timedatectl status || true
    run_sudo hwclock -r || true
    log "DONE. No reboot needed; RTC is re-anchored after each NTP sync."
    [[ -n "${BACKUP_DIR:-}" && -d "$BACKUP_DIR" ]] && log "Backup in: $BACKUP_DIR"

# --- uninstall ---------------------------------------------------------------
else
    backup_unit

    if [[ -f "$UNIT_PATH" ]] || systemctl is-enabled "$UNIT_NAME" >/dev/null 2>&1; then
        log "Disabling $UNIT_NAME"
        run_sudo systemctl disable --now "$UNIT_NAME" >/dev/null 2>&1 || true
        run_sudo rm -f "$UNIT_PATH" "$WANTS_LINK"
        run_sudo systemctl daemon-reload
    else
        log "$UNIT_NAME: already absent"
    fi

    log "Verification:"
    [[ -f "$UNIT_PATH" ]] && die "$UNIT_PATH still exists after uninstall" || log "$UNIT_PATH removed"
    systemctl is-enabled "$UNIT_NAME" 2>&1 || true
    log "DONE. RTC will reset to 1970 on the next power cycle again."
    [[ -n "${BACKUP_DIR:-}" && -d "$BACKUP_DIR" ]] && log "Backup in: $BACKUP_DIR"
fi
