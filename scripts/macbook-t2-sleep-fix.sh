#!/usr/bin/env bash
# macbook-t2-sleep-fix.sh — S3 suspend/resume fix for T2 MacBook Pros on
# CachyOS / Arch with Limine + systemd, dGPU (amdgpu) driving the panel.
#
# What it does (idempotent; safe to re-run):
#   * Removes the legacy suspend-fix-t2.service that force-unloads the
#     (long-gone) apple-bce module before sleep — t2linux warns this breaks
#     t2bce resume. Replaced by in-tree t2bce_* on modern kernels.
#   * /etc/modules-load.d/t2.conf: apple-bce -> t2bce_vhci
#   * Limine KERNEL_CMDLINE[default]: append the t2linux trio, preserving
#     everything already there: intel_iommu=on iommu=pt pm_async=off
#     (pm_async=off serialises suspend/resume instead of racing async PM.)
#   * /etc/systemd/sleep.conf.d/10-macbook-s3.conf: MemorySleepMode=deep
#     (S3), SuspendState=mem. Hibernation is disabled only when there is no
#     real swap / resume= (zram-only systems cannot hibernate).
#   * /etc/systemd/logind.conf.d/10-macbook-lid.conf: lid close -> suspend.
#   * /etc/mkinitcpio.conf: early-load t2bce_dma, t2bce_core, t2bce_vhci.
#   * Rebuilds initramfs + Limine entries (limine-mkinitcpio, or
#     mkinitcpio -P + limine-update as a fallback).
#
# Deliberately NOT done (no evidence on a dGPU-primary machine):
#   * No apple_gmux.force_igd / i915.* — the iGPU is not enumerated on
#     dGPU-primary T2 Macs. Trying iGPU-primary is a separate experiment:
#     add apple_gmux.force_igd=1 and i915.enable_guc=3, rebuild, reboot,
#     check `lspci -s 00:02.0`. If the iGPU still never appears, switching
#     is unavailable on that unit — stay on the dedicated card.
#   * No amdgpu.dpm=0 / runpm / dcdebugmask (Polaris has no runtime PM).
#   * No acpi_osi=Darwin / reboot=pci (older MacBooks only).
#
# sudo: uses SUDO_ASKPASS + `sudo -A` when an askpass helper is available
# (installs paru, then ksshaskpass via paru, first if missing), plain `sudo`
# and pacman only as fallbacks.
# Backups of every touched file go to ~/macbook-sleep-fix-backup-<ts>/.
# A reboot is required afterwards; then test:  sudo systemctl suspend
#
# Usage:  ./macbook-t2-sleep-fix.sh [--dry-run] [--skip-rebuild] [--force]
set -euo pipefail

DRY_RUN=0
SKIP_REBUILD=0
FORCE=0

usage() {
    sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'
    echo
    echo "Usage: $0 [--dry-run] [--skip-rebuild] [--force]"
    echo "  --dry-run      Detect + print planned actions, change nothing"
    echo "  --skip-rebuild Skip initramfs/Limine rebuild"
    echo "  --force        Bypass MacBook/T2 hardware checks"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --skip-rebuild) SKIP_REBUILD=1 ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

log()  { printf '[macbook-sleep-fix] %s\n' "$*"; }
warn() { printf '[macbook-sleep-fix] WARNING: %s\n' "$*" >&2; }
die()  { printf '[macbook-sleep-fix] ERROR: %s\n' "$*" >&2; exit 1; }

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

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
need_cmd python3

if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    if [[ "${ID:-}" != "cachyos" && "${ID:-}" != "arch" && "${ID_LIKE:-}" != *arch* ]]; then
        warn "OS is '${ID:-unknown}', not CachyOS/Arch — continuing anyway (Limine layout assumed)"
    fi
fi

MODEL="$(hostnamectl 2>/dev/null | awk -F': ' '/Hardware Model/ {print $2}' || true)"
IS_T2_MAC=0
if [[ "$MODEL" =~ ^MacBookPro1[3-6], ]]; then IS_T2_MAC=1; fi
if command -v lspci >/dev/null 2>&1 && lspci -nn 2>/dev/null | grep -qi '106b:1801'; then
    IS_T2_MAC=1   # T2 BCE bridge controller present
fi
if [[ $IS_T2_MAC -eq 0 && $FORCE -eq 0 ]]; then
    die "Hardware model '${MODEL:-unknown}' does not look like a T2 MacBookPro (no 106b:1801). Re-run with --force if you really mean it."
fi
log "Target: ${MODEL:-unknown} (T2: $IS_T2_MAC)"

LIMINE_CONF=""
for candidate in /etc/default/limine /etc/defaults/limine; do
    [[ -f "$candidate" ]] && { LIMINE_CONF="$candidate"; break; }
done
[[ -n "$LIMINE_CONF" ]] || die "No Limine config found at /etc/default/limine or /etc/defaults/limine"
log "Limine config: $LIMINE_CONF"

HAS_DEEP=0
[[ -r /sys/power/mem_sleep ]] && grep -qw deep /sys/power/mem_sleep && HAS_DEEP=1
[[ $HAS_DEEP -eq 1 ]] || warn "S3 ('deep') not advertised in /sys/power/mem_sleep — S3 drop-in will be skipped"

[[ -f /etc/mkinitcpio.conf ]] || warn "/etc/mkinitcpio.conf not found — mkinitcpio step will be skipped"

if [[ $DRY_RUN -eq 1 ]]; then
    log "DRY RUN — would: remove suspend-fix-t2.service; fix t2.conf;"
    log "  append intel_iommu=on iommu=pt pm_async=off to $LIMINE_CONF;"
    log "  write sleep.conf.d + logind.conf.d drop-ins (deep=$HAS_DEEP);"
    log "  add t2bce_* to mkinitcpio MODULES; rebuild initramfs/Limine (skip_rebuild=$SKIP_REBUILD)."
    exit 0
fi

# --- helpers -----------------------------------------------------------------
BACKUP_DIR="$HOME/macbook-sleep-fix-backup-$(date +%Y%m%d-%H%M%S)"
backup_file() {
    [[ -f "$1" ]] || return 0
    mkdir -p "$BACKUP_DIR"
    run_sudo cp -a "$1" "$BACKUP_DIR/$(basename "$1")"
    log "Backed up $1 -> $BACKUP_DIR/"
}

write_root_file() { # write_root_file <dest>  (content on stdin)
    run_sudo mkdir -p "$(dirname "$1")"
    run_sudo tee "$1" >/dev/null
}

# --- 0. paru + askpass (so later sudo calls don't need a terminal) ----------
if command -v pacman >/dev/null 2>&1 && ! command -v paru >/dev/null 2>&1; then
    log "Installing paru (CachyOS repo) ..."
    run_sudo pacman -S --needed --noconfirm paru \
        || warn "paru install failed — falling back to pacman"
fi
if ! command -v ksshaskpass >/dev/null 2>&1; then
    if command -v paru >/dev/null 2>&1; then
        log "Installing ksshaskpass for sudo -A (paru) ..."
        run_sudo paru -S --needed --noconfirm ksshaskpass \
            || warn "ksshaskpass install failed — falling back to plain sudo prompts"
    elif command -v pacman >/dev/null 2>&1; then
        log "Installing ksshaskpass for sudo -A (pacman fallback) ..."
        run_sudo pacman -S --needed --noconfirm ksshaskpass \
            || warn "ksshaskpass install failed — falling back to plain sudo prompts"
    fi
    [[ -x /usr/bin/ksshaskpass ]] && export SUDO_ASKPASS=/usr/bin/ksshaskpass
fi

# --- 1. backups --------------------------------------------------------------
backup_file "$LIMINE_CONF"
backup_file /etc/mkinitcpio.conf
backup_file /etc/modules-load.d/t2.conf
backup_file /etc/systemd/system/suspend-fix-t2.service
backup_file /etc/systemd/sleep.conf.d/10-macbook-s3.conf
backup_file /etc/systemd/logind.conf.d/10-macbook-lid.conf

# --- 2. remove legacy apple-bce suspend service ------------------------------
if [[ -f /etc/systemd/system/suspend-fix-t2.service ]] \
   || systemctl is-enabled suspend-fix-t2.service >/dev/null 2>&1; then
    log "Removing legacy suspend-fix-t2.service (apple-bce unload breaks t2bce resume)"
    run_sudo systemctl disable suspend-fix-t2.service >/dev/null 2>&1 || true
    run_sudo rm -f /etc/systemd/system/suspend-fix-t2.service \
        /etc/systemd/system/sleep.target.wants/suspend-fix-t2.service
    run_sudo systemctl daemon-reload
else
    log "suspend-fix-t2.service: already absent"
fi
# Flag any other unit still unloading apple-bce (do not auto-delete unknowns).
for unit in /etc/systemd/system/*.service /usr/lib/systemd/system/*.service; do
    [[ -f "$unit" ]] || continue
    grep -q 'apple[-_]bce' "$unit" 2>/dev/null \
        && warn "unit still references apple-bce, left untouched: $unit"
done

# --- 3. modules-load: t2bce_vhci ---------------------------------------------
log "Writing /etc/modules-load.d/t2.conf (t2bce_vhci)"
printf 't2bce_vhci\n' | write_root_file /etc/modules-load.d/t2.conf

# --- 4. Limine cmdline: append t2linux trio, idempotently --------------------
log "Updating KERNEL_CMDLINE in $LIMINE_CONF"
run_sudo python3 - "$LIMINE_CONF" <<'PYEOF'
import re, sys
path = sys.argv[1]
params = ["intel_iommu=on", "iommu=pt", "pm_async=off"]
text = open(path).read()
m = re.search(r'^(KERNEL_CMDLINE\[default\]\+=")([^"]*)(")', text, re.M)
if m:
    have = m.group(2).split()
    keys = {h.split("=", 1)[0] for h in have}
    added = [p for p in params if p.split("=", 1)[0] not in keys]
    if added:
        new = m.group(2) + " " + " ".join(added)
        text = text[:m.start(2)] + new + text[m.end(2):]
        print("  appended:", " ".join(added))
    else:
        print("  cmdline params already present")
else:
    text = text.rstrip("\n") + '\nKERNEL_CMDLINE[default]+="' + " ".join(params) + '"\n'
    print("  no KERNEL_CMDLINE[default] line — added one")
open(path, "w").write(text)
PYEOF

# --- 5. systemd sleep (S3) + lid drop-ins ------------------------------------
if [[ $HAS_DEEP -eq 1 ]]; then
    # Hibernate only when there is a real swap device / resume= to use.
    HIBERNATE_OK=0
    # Real (non-zram) swap in /proc/swaps (skip header)?
    if awk 'NR>1 && $1 !~ /zram/ {f=1} END {exit !f}' /proc/swaps 2>/dev/null; then HIBERNATE_OK=1; fi
    grep -q 'resume=' /proc/cmdline 2>/dev/null && HIBERNATE_OK=1
    log "Writing /etc/systemd/sleep.conf.d/10-macbook-s3.conf (deep; hibernate_ok=$HIBERNATE_OK)"
    {
        echo "[Sleep]"
        echo "AllowSuspend=yes"
        echo "MemorySleepMode=deep"
        echo "SuspendState=mem"
        if [[ $HIBERNATE_OK -eq 0 ]]; then
            echo "AllowHibernation=no"
            echo "AllowSuspendThenHibernate=no"
            echo "AllowHybridSleep=no"
        fi
    } | write_root_file /etc/systemd/sleep.conf.d/10-macbook-s3.conf
else
    warn "Skipping S3 sleep drop-in (deep not advertised)"
fi

log "Writing /etc/systemd/logind.conf.d/10-macbook-lid.conf"
write_root_file /etc/systemd/logind.conf.d/10-macbook-lid.conf <<'EOF'
[Login]
HandleLidSwitch=suspend
HandleLidSwitchExternalPower=suspend
HandleLidSwitchDocked=ignore
EOF

# --- 6. early t2bce in initramfs ---------------------------------------------
if [[ -f /etc/mkinitcpio.conf ]]; then
    log "Updating MODULES in /etc/mkinitcpio.conf"
    run_sudo python3 - /etc/mkinitcpio.conf <<'PYEOF'
import re, sys
path = sys.argv[1]
mods = ["t2bce_dma", "t2bce_core", "t2bce_vhci"]
text = open(path).read()
m = re.search(r'^MODULES=\(([^)]*)\)', text, re.M)
if not m:
    print("  no MODULES= line — skipped")
else:
    have = m.group(1).split()
    added = [x for x in mods if x not in have]
    if added:
        text = text[:m.start(1)] + " ".join(have + added) + text[m.end(1):]
        open(path, "w").write(text)
        print("  added:", " ".join(added))
    else:
        print("  t2bce_* already in MODULES")
PYEOF
fi

# --- 7. rebuild initramfs + Limine -------------------------------------------
if [[ $SKIP_REBUILD -eq 0 ]]; then
    if command -v limine-mkinitcpio >/dev/null 2>&1; then
        log "Rebuilding initramfs + Limine entries (limine-mkinitcpio)"
        run_sudo limine-mkinitcpio
    elif command -v mkinitcpio >/dev/null 2>&1; then
        log "Rebuilding initramfs (mkinitcpio -P)"
        run_sudo mkinitcpio -P
        command -v limine-update >/dev/null 2>&1 && run_sudo limine-update
    else
        warn "No limine-mkinitcpio / mkinitcpio found — rebuild skipped"
    fi
else
    log "Skipping rebuild (--skip-rebuild)"
fi

# --- 8. verify ---------------------------------------------------------------
log "Verification:"
systemd-analyze cat-config systemd/sleep.conf 2>/dev/null | grep -A8 '10-macbook' || true
systemd-analyze cat-config systemd/logind.conf 2>/dev/null | grep -A4 '10-macbook' || true
[[ -r /boot/limine.conf ]] && run_sudo grep -m1 'cmdline:' /boot/limine.conf || true
systemctl is-enabled suspend-fix-t2.service 2>&1 || true
echo "Current (pre-reboot) /proc/cmdline: $(cat /proc/cmdline)"
echo "mem_sleep: $(cat /sys/power/mem_sleep 2>/dev/null || echo unknown)"
log "DONE. Reboot, then test:  sudo systemctl suspend"
log "Backups in: $BACKUP_DIR"
