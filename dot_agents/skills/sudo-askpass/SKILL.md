---
name: sudo-askpass
description: >-
  Privileged shell and command execution with sudo -A and the custom
  agentaskpass helper (QtKeychain/KWallet, pre-filled dialog) when sudo -n
  or an interactive password prompt fails. Use for root shells, driver
  installation, rmmod/modprobe, dmesg, and hardware tests.
  NOT for bypassing sudo policy or requesting passwords.
---

# sudo-askpass

Use `agentaskpass` for authorized privileged operations. Do not ask the
user to type a password into the agent.

1. Locate or build the helper (source: `~/src/agentaskpass`):

   ```bash
   ASKPASS="$HOME/.local/bin/agentaskpass"
   test -x "$ASKPASS" || {
     cmake -S "$HOME/src/agentaskpass" -B "$HOME/src/agentaskpass/build" \
       -DCMAKE_BUILD_TYPE=Release >/dev/null
     cmake --build "$HOME/src/agentaskpass/build" -j
     cp "$HOME/src/agentaskpass/build/agentaskpass" "$ASKPASS"
   }
   ```

2. Authenticate through sudo's askpass interface:

   ```bash
   export SUDO_ASKPASS="$ASKPASS"
   sudo -A -v
   ```

   The dialog always appears (masked field pre-filled from KWallet,
   command line shown). The user must confirm it — preserve `DISPLAY`
   and `WAYLAND_DISPLAY`, give it a long timeout (e.g. 280s), and wait.
   It never silently reuses the password.

3. Run privileged commands with `sudo -A`. For a root shell:

   ```bash
   sudo -A bash -lc 'command...'
   ```

   Repeat the `SUDO_ASKPASS` export for separate tool calls unless they
   already export it. The same prefix works for individual commands:

   ```bash
   env SUDO_ASKPASS="$ASKPASS" sudo -A command...
   ```

## Gotchas

- `sudo: no askpass program specified` means `SUDO_ASKPASS` is unset;
  setting only `SSH_ASKPASS` is insufficient for sudo.
- Do not use `sudo -n` as a workaround. It can still fail with `a password
  is required`; use `sudo -A` without `-n` so the askpass helper is used.
- **Never retry blindly.** Three bad passwords trigger `pam_faillock`
  and lock sudo for ~10 minutes. If a `sudo -A` run fails, ask the user
  whether they entered the correct password before trying again.
- `agentaskpass` is sudo-only (wallet key `sudo`). Do not point
  `SSH_ASKPASS` at it; use `ksshaskpass` for ssh-add.
- The wallet is unlocked at login via `pam_kwallet5` (wallet password
  must equal the login password). If it is locked, a kwalletd unlock
  prompt appears before the askpass dialog.
- If the helper is missing or its prompt cannot be shown, report the
  privileged step as blocked. Do not bypass sudoers or request the
  password.
