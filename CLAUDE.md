## Active constraints
- 2026-08-21: Leave NODE_OPTIONS / disable-process-title.js workaround alone — user is still evaluating it (dot_zshrc:15-16, dot_config/node/disable-process-title.js).

## Hardware
- 2026-12-29: User plugged in an AIC8800 USB WiFi module as a test device for driver-change confirmation (AIC8800-Linux-Driver). Not visible from the Linux VM yet (no `0a12` in `lsusb`, no `wlan*` iface) — USB passthrough likely not enabled; re-check before hardware tests.
- 2026-12-30: The AIC8800D80 was subsequently visible on `7.4.0-6-cachyos` (`0a12`, `wlan0`). Historical physical unplug/replug/`rmmod` results were verified for PR160 `de18e50c38b2035b52d382c817f46bb01fcfc5eb` and PR161 `ca1f61d1b8179ce60b91f23317a892307efbfd72`: no close warning, WLAN reconnected, and sysrq showed no blocked `kthread_stop`. PR158 `ef908b472921419734ca98af875313f8236f730d` reproduced the pre-existing fdrv `rwnx_close ... not finish` warning tracked by #160; this is not loader-teardown verification.
- Validation policy: batch required hardware checks into one physical cycle per distinct driver stack. For test-only pushes with no driver-source change, reuse the prior hardware evidence and record source equivalence; do not demand another physical replug cycle. Any driver-source change requires a new consolidated cycle with the exact head SHA, kernel, commands, and dmesg.

## agentaskpass (sudo -A helper)
- 2026-12-30: Custom helper at `~/.local/bin/agentaskpass` (source `~/src/agentaskpass`, Qt6/QtKeychain). Use `SUDO_ASKPASS=$HOME/.local/bin/agentaskpass sudo -A ...`; full procedure in the `sudo-askpass` skill.
- Dialog ALWAYS appears, pre-filled (masked) from KWallet; the user must confirm — never assume silent reuse. Give the dialog a long timeout and wait for the user.
- NEVER retry a failed `sudo -A` blindly: 3 bad passwords trigger `pam_faillock` and lock sudo for ~10 min. Ask the user first whether they entered the correct password.
- Wallet unlocks at login via `pam_kwallet5` only if the wallet password equals the login password. `agentaskpass` is sudo-only (wallet key `sudo`); use `ksshaskpass` for `SSH_ASKPASS`.

## Symptoms
- 2026-08-21: "history | grep -i radar" in an open interactive shell only returned 1 line ("1455 history | grep Radar-Triage-Agent-Skill") — "there must be many more entries - this looks very sparse".
- 2026-08-21: ran `create-dmg --volname "rTerm" ... "rTerm-beta1.dmg" rTerm\ 2026-08-18\ 09-00-35` in ~/rdev/rTerm/dist recently; "history | grep -i dmg" in the live shell doesn't surface it.
