# iMac Pro — Thunderbolt / UltraFine 5K display investigation

Date: 2026-12-27. Machine: `iMacPro1,1` (hostname `iMacPro`), CachyOS,
kernel `7.4.0-6-cachyos`, KDE Plasma 6.8.4 / KWin Wayland,
GPU: AMD Radeon Pro Vega 56 (`amdgpu`).

## Hardware involved

- Two Intel Alpine Ridge Thunderbolt 3 controllers:
  - `domain0`: NHI `0000:08:00.0` (8086:15d2) + xHCI `0000:09:00.0` (8086:15d4)
  - `domain1`: NHI `0000:4e:00.0` (8086:15d2) + xHCI `0000:4f:00.0` (8086:15d4)
  - Root ports `0000:05:02.0` / `0000:05:03.0`, bridges 8086:1578 / 8086:15d3.
- Two LG UltraFine 5K displays (both in boltd store / `kwinoutputconfig.json`):
  - serial `556656` → `DP-2` + `DP-3` (two 2560×2880 halves)
  - serial `559515` → `DP-4` + `DP-5`
  - Only one display is currently connected to this machine (the `556656`
    one, normally on `domain1` / `1-1`).
- The "bolt / lightning symbol" port is `domain1` (`4e:00.0`). It is the
  port that hot-plugs reliably when the chain is healthy. The other
  chain (`domain0`) is flaky for hot-plug. The display and cable were
  verified working on another computer.

## Symptom 1 — display not detected at all (idle hot-plug failure)

### Cause: `mbp143-thunderbolt` DKMS with `apple_rtd3=1`

- Package `mbp143-thunderbolt-dkms 1.2.0-1` (installed 2026-12-26) replaces
  the stock `thunderbolt.ko` with a patched driver whose
  `thunderbolt.apple_rtd3` parameter defaults to **MacBookPro14,3 only**
  (`-1`). `/etc/default/limine` forced `thunderbolt.apple_rtd3=1`
  ("every Mac"), so on the iMac Pro the driver powered both Alpine Ridge
  controllers off when idle (`power off when idle, with 0000:09:00.0`).
- With the controllers powered off, re-plugging produced **zero** kernel
  events: the firmware hot-plug GPE that wakes them on MBP14,3 does not
  do so on the iMac Pro. Both NHIs and xHCIs showed
  `power/runtime_status = suspended`.
- Workaround that proved the cause: writing `on` to
  `/sys/bus/pci/devices/0000:{08,09,4e,4f}:00.0/power/control` brought
  the display straight back (`thunderbolt 1-1: LG Electronics UltraFine 5K`).

### Fix applied

- Removed `mbp143-thunderbolt-dkms` (`pacman -Rns`); stock
  `kernel/drivers/thunderbolt/thunderbolt.ko.zst` restored
  (srcversion `B8E2C2E8…`), `dkms status` empty.
- Dropped `thunderbolt.apple_rtd3` from `/etc/default/limine` and
  regenerated with `limine-update`. Backup: `/etc/default/limine.bak-rtd3`.

## Symptom 2 — display lost after suspend/wake (independent of the DKMS)

Reproduced repeatedly, on the stock driver as well as on the DKMS
driver, with both `deep` (S3) and `s2idle`:

```
thunderbolt 0000:4e:00.0: Unable to change power state from D3cold to D0, device inaccessible
thunderbolt 0000:4e:00.0: PCIe Down path activation failed: -108
xhci_hcd 0000:4f:00.0: Controller not ready at resume -19
```

Both chains go D3cold during system suspend and do not power back on
resume; the DP tunnels die while the TB switch (`1-1`) stays enumerated
(stale). The internal `eDP-1` display recovers fine.

### Things tried, none recovered the display after a wake

- Unplug/replug on either port (no kernel activity at all).
- `power/control=on` on the TB devices.
- Deauthorize/authorize `1-1` (fails: `Input/output error`, `tb_cfg_read`
  / `tb_cfg_write` warnings).
- `modprobe -r thunderbolt && modprobe thunderbolt` — made it worse:
  both NHIs then failed to probe (`timeout resetting host router`,
  `cannot enable interrupts`). Only a reboot restores the chain.
- Runtime-PM pin udev rule (below): did not help — system suspend
  D3colds the chain regardless of runtime PM.
- `s2idle` instead of `deep`: identical failure. `deep` is deliberate
  here anyway: `/etc/systemd/sleep.conf.d/10-deep-sleep.conf` sets
  `MemorySleepMode=deep`, matching `scripts/macbook-t2-sleep-fix.sh`
  (S3 for T2 + amdgpu).
- LTS kernel (6.18): user reports it was tried previously and behaved
  the same. Boot order was **not** changed for this test (a temporary
  edit was reverted; `timeout: 5`, `default_entry: 2`,
  `remember_last_entry: yes`).

### Suspend hook (pending test)

- `/usr/lib/systemd/system-sleep/90-thunderbolt-resume.sh`:
  - `pre suspend`: `modprobe -r thunderbolt_net`, `modprobe -r thunderbolt`
  - `post suspend`: PCI-reset both NHIs, `modprobe thunderbolt`
  - Log: `/var/log/thunderbolt-suspend-hook.log`
- First version was installed in `/etc/systemd/system-sleep/`, which
  this systemd version **does not read** — the man page lists only
  `/usr/lib/systemd/system-sleep/`, and the hook never ran (no log).
  Moved to `/usr/lib/systemd/system-sleep/` on 2026-12-27 17:42.
- Unload/reload **while awake** was validated: `1-1` re-enumerated and
  DP-2/DP-3 came back.
- Suspend test with the hook in the correct location (2026-12-27
  17:46–17:52): hook ran — pre-unload `rc=0`, post PCI resets
  `rc=1` (failed), `modprobe thunderbolt rc=0` but both NHIs then
  failed to probe (`D3cold to D0, device inaccessible`,
  `timeout resetting host router`, `-EINVAL`). The hook does not
  recover the chain; only a reboot does. See
  `/var/log/thunderbolt-suspend-hook.log`.

## Other changes made during the investigation

- `/etc/udev/rules.d/99-thunderbolt-no-runtime-pm.rules`: pins
  `power/control=on` for 8086:15d2/15d4/15d3/1578 and root ports
  2032/2033. Verified applied at boot (all `active`/`on`). Did not fix
  suspend; kept for now, harmless.
- Suspend targets were masked (`suspend.target`, `hibernate.target`,
  `hybrid-sleep.target`) as a stop-gap, then **unmasked** again for the
  hook test.
- All privileged operations used `SUDO_ASKPASS=/usr/bin/ksshaskpass
  sudo -A`.

## Conclusion (2026-12-27, revised)

**With the `mbp143` DKMS driver, `apple_rtd3=1`, and the display on
the bolt-symbol (`domain1`) port, suspend works.** Tested
2026-12-27 18:21–18:22: S3 (`deep`), DP-2/DP-3 still connected after
wake, no Thunderbolt errors in the resume log. The user had observed
this behaviour previously; the earlier DKMS suspend failures in this
investigation were on the other chain / with both displays involved.

The stock driver, by contrast, loses both chains on every wake, and
no hook, runtime-PM pin, `s2idle`, or unload/reload recovers it.

Current working configuration:

- `mbp143-thunderbolt-dkms 1.2.1` (Thunderbolt driver unchanged from
  1.2.0; 1.2.1 only adds MBP-only fault mitigations, off by default)
- `thunderbolt.apple_rtd3=1` in `/etc/default/limine`
- Suspend targets unmasked; `MemorySleepMode=deep` (S3)
- Single display on the bolt-symbol port (`domain1`, `1-1`)
- The suspend hook and runtime-PM udev rule from earlier experiments
  were removed for this test and should stay removed.

## Open questions / next steps

1. If a second UltraFine 5K is attached to `domain0`, test both
   displays through a suspend — historically only one chain recovered.
2. Untested: `acpi_osi=Darwin` (explicitly rejected in
   `scripts/macbook-t2-sleep-fix.sh` for lack of evidence) or a newer
   upstream Thunderbolt resume fix.
