# AGENTS.md

Guidance for Claude Code and other agents working in this repository.

## Commands

```bash
# Apply dotfiles to $HOME
chezmoi apply

# Pull latest and apply
chezmoi update --verbose

# Preview changes before applying
chezmoi diff

# Edit a tracked file and apply
chezmoi edit --apply ~/.zshrc

# Re-add a file after editing it in-place
chezmoi add ~/.zshrc

# Manually clone external repos (if SSH was unavailable at bootstrap)
chezmoi-clone-repos
```

The `~/.pi/agent` files are templates and pi rewrites them. Don't `chezmoi add` them (that would commit the API key to this public repo); copy changes with `chezmoi merge <file>`.

## Architecture

Chezmoi-managed dotfiles. Source dir: `~/.dotfiles` (this repo).
Chezmoi copies tracked files to `$HOME` as real files (no symlinks for config).

### Source layout

| Source path | Deployed to | OS |
|---|---|---|
| `dot_zshrc` | `~/.zshrc` | all |
| `dot_zshrc.alias` | `~/.zshrc.alias` | all |
| `dot_zsh_plugins.txt` | `~/.zsh_plugins.txt` | all |
| `dot_config/` | `~/.config/` | all (some entries macOS-only) |
| `dot_pi/agent/` | `~/.pi/agent/` (`settings.json`, `models.json`; API key from chezmoi data `piApiKey`) | all |
| `private_Library/` | `~/Library/` | macOS only |
| `.chezmoiremove` | removes a stale `~/.claude/skills` symlink (skipped if it is a real dir) | all |

### Bootstrap (new machine)

```bash
# macOS
brew install chezmoi
git clone https://github.com/ronnyf/dotfiles.git ~/.dotfiles
chezmoi init --source ~/.dotfiles
chezmoi apply --source ~/.dotfiles

# Linux (CachyOS/Arch)
sudo pacman -S chezmoi git
git clone https://github.com/ronnyf/dotfiles.git ~/.dotfiles
chezmoi init --source ~/.dotfiles
chezmoi apply --source ~/.dotfiles
```

### Scripts (in `.chezmoiscripts/`)

All scripts live flat in `.chezmoiscripts/`; subdirectories are not scanned.

| Script | When | What |
|---|---|---|
| `run_once_before_00-unstow.sh` | Once | Remove stow symlinks (migration) |
| `run_once_before_install-external-repos.sh` | Once | Clone neovim, TPM |
| `run_onchange_before_install-homebrew-bundle.sh.tmpl` | Brewfile changes | `brew bundle install` |
| `run_onchange_before_install-packages.sh.tmpl` | packages.txt changes | `paru -S` |
| `run_onchange_after_set-macos-defaults.sh` | Script changes | Keyboard, Finder, Dock, screenshot defaults |
| `run_onchange_after_disable-macos-animations.sh` | Script changes | Disable macOS UI animations |
| `run_onchange_after_init-macos-machine.sh.tmpl` | Script changes | Set hostname from `machineName` |
### Day-to-day sync

```bash
# On this machine after editing
chezmoi cd
git add -A && git commit -m "update dotfiles" && git push
exit

# On other machines
chezmoi update --verbose
```
