#!/bin/bash

# Symlink dotfiles from ~/.dotfiles into $HOME
# Backs up existing files to ~/.dotfiles_old

set -e

HOME="${HOME:?HOME is not set}"
dir="$HOME/.dotfiles"
olddir="$HOME/.dotfiles_old"

# Files/dirs to symlink directly into $HOME
files=(
  .ackrc
  .cvimrc
  .dir_colors
  .git_template
  .gitconfig
  .githelpers
  .ideavimrc
  .inputrc
  .lesskey
  .minttyrc
  .ripgreprc
  .tmux.conf
  .vim
  .vimperator
  .vimperatorrc
  .vimrc
  .vimrc.bundles
  .vimrc.remaps
  .vsvimrc
  .wezterm.lua
  .zprezto
  .aider.conf.yml
)

# Subdirectories inside .config to symlink individually
config_dirs=(
  aiolos-rc
  ConEmu
  fish
  fisher
  machine
  nvim
  os-theme
  omf
  rclone
  styring
  tridactyl
  wezterm
)

# Native Linux (not WSL): skip Windows-only configs and link the Linux git overrides
native_linux=""
if ! grep -qi microsoft /proc/version 2>/dev/null; then
  native_linux=1
  config_dirs=("${config_dirs[@]/ConEmu}")
  linux_links=(
    ".gitconfig.local:.gitconfig.linux"
    # The folder also holds the machine's own wherdr.env, so link the file, not the folder.
    ".config/wherdr/Caddyfile:.config/wherdr/Caddyfile"
    # The folder, not the file: opencode does not load a plugin file that is a symlink.
    # herdr's freeze.sh reads what herdr-state.js writes (opencode session and status).
    ".config/opencode/plugin:.config/opencode/plugin"
  )
fi

# Files inside .claude to symlink individually when ~/.claude is a real dir
claude_items=(
  CLAUDE.md
  settings.json
  agents
  mcp-servers.json
  hooks
  output
  skills
  commands
  keybindings.json
  scripts
  skills-sources.json
  skills-sources.lock.json
)

mkdir -p "$olddir"

# link_one SOURCE TARGET: back up a real file at TARGET, then symlink it to SOURCE.
link_one() {
  local src="$1" dst="$2" name
  [ -e "$src" ] || { echo "  skip ${src#$dir/} (missing)"; return; }
  name="${dst#$HOME/}"
  mkdir -p "$(dirname "$dst")"
  if [ -e "$dst" ] && [ ! -L "$dst" ]; then
    mv "$dst" "$olddir/$(echo "$name" | tr / _)"
    echo "  backed up $name"
  fi
  ln -sfn "$src" "$dst"
  echo "  $name -> $src"
}

echo "=== Linking dotfiles ==="
for file in "${files[@]}"; do
  [ -e "$dir/$file" ] || { echo "  skip $file (not in repo)"; continue; }
  if [ -e "$HOME/$file" ] && [ ! -L "$HOME/$file" ]; then
    mv "$HOME/$file" "$olddir/"
    echo "  backed up $file"
  fi
  ln -sfn "$dir/$file" "$HOME/$file"
  echo "  $file -> $dir/$file"
done

for pair in "${linux_links[@]}"; do
  mkdir -p "$(dirname "$HOME/${pair%%:*}")"
  ln -sfn "$dir/${pair#*:}" "$HOME/${pair%%:*}"
  echo "  ${pair%%:*} -> $dir/${pair#*:}"
done

echo ""
echo "=== Linking bin ==="
if [ -e "$HOME/bin" ] && [ ! -L "$HOME/bin" ]; then
  mv "$HOME/bin" "$olddir/bin-backup"
  echo "  backed up ~/bin"
fi
ln -sfn "$dir/bin" "$HOME/bin"
echo "  bin -> $dir/bin"

echo ""
echo "=== Linking .config subdirectories ==="
mkdir -p "$HOME/.config"
for sub in "${config_dirs[@]}"; do
  [ -n "$sub" ] || continue
  [ -e "$dir/.config/$sub" ] || { echo "  skip .config/$sub (not in repo)"; continue; }
  if [ -e "$HOME/.config/$sub" ] && [ ! -L "$HOME/.config/$sub" ]; then
    mv "$HOME/.config/$sub" "$olddir/config-$sub"
    echo "  backed up .config/$sub"
  fi
  ln -sfn "$dir/.config/$sub" "$HOME/.config/$sub"
  echo "  .config/$sub -> $dir/.config/$sub"
done

echo ""
echo "=== Linking .claude config ==="
# Two layouts are supported:
#  - ~/.claude is a link to $dir/.claude (whole dir, so Claude's runtime state also
#    lands in the repo dir). Used when ~/.claude does not exist yet.
#  - ~/.claude is a real dir and only the items above are linked into it.
#    Set CLAUDE_LINK_ITEMS=1 to force this layout on a fresh machine.
if [ ! -e "$HOME/.claude" ] && [ ! -L "$HOME/.claude" ] && [ "${CLAUDE_LINK_ITEMS:-0}" != 1 ]; then
  ln -sfn "$dir/.claude" "$HOME/.claude"
  echo "  .claude -> $dir/.claude"
fi
# When ~/.claude is itself a link to $dir/.claude, the items are already in place.
if [ "$(realpath "$HOME/.claude" 2>/dev/null)" = "$(realpath "$dir/.claude")" ]; then
  echo "  ~/.claude -> $dir/.claude, nothing to link"
  claude_items=()
fi
mkdir -p "$HOME/.claude"
for item in "${claude_items[@]}"; do
  if [ -e "$HOME/.claude/$item" ] && [ ! -L "$HOME/.claude/$item" ]; then
    mv "$HOME/.claude/$item" "$olddir/claude-$item"
    echo "  backed up .claude/$item"
  fi
  ln -sfn "$dir/.claude/$item" "$HOME/.claude/$item"
  echo "  .claude/$item -> $dir/.claude/$item"
done

echo ""
echo "=== Linking Codex config ==="
# Codex reads ~/.codex/hooks.json for hooks (~/.codex/AGENTS.md is linked further down).
# Skills shared with Claude go into ~/.agents/skills, which Codex scans.
mkdir -p "$HOME/.codex" "$HOME/.agents/skills"
for item in hooks.json; do
  if [ -e "$HOME/.codex/$item" ] && [ ! -L "$HOME/.codex/$item" ]; then
    mv "$HOME/.codex/$item" "$olddir/codex-$item"
    echo "  backed up .codex/$item"
  fi
  ln -sfn "$dir/.codex/$item" "$HOME/.codex/$item"
  echo "  .codex/$item -> $dir/.codex/$item"
done
for skill in loop-speed-intervention; do
  ln -sfn "$dir/.claude/skills/$skill" "$HOME/.agents/skills/$skill"
  echo "  .agents/skills/$skill -> $dir/.claude/skills/$skill"
done

if [ -n "$native_linux" ]; then
  echo ""
  echo "=== Linking systemd user units (native Linux) ==="
  mkdir -p "$HOME/.config/systemd/user"
  units=()
  for unit_path in "$dir"/.config/systemd/user/*.service "$dir"/.config/systemd/user/*.timer "$dir"/.config/systemd/user/*.path "$dir"/.config/systemd/user/*.socket "$dir"/.config/systemd/user/*.slice; do
    [ -e "$unit_path" ] || continue
    unit="$(basename "$unit_path")"
    target="$HOME/.config/systemd/user/$unit"
    if [ -e "$target" ] && [ ! -L "$target" ]; then
      mv "$target" "$olddir/systemd-$unit"
      echo "  backed up .config/systemd/user/$unit"
    fi
    ln -sfn "$unit_path" "$target"
    echo "  .config/systemd/user/$unit -> $unit_path"
    units+=("$unit")
  done
  if [ ${#units[@]} -gt 0 ]; then
    echo "  to start them: systemctl --user daemon-reload && systemctl --user enable --now ${units[*]}"
  fi

  echo ""
  echo "=== Linking single files (native Linux) ==="
  # Paths are the same under $HOME and in the repo. Whole files or dirs, so the
  # app's other files (caches, state) stay out of the repo.
  linux_items=(
    .config/alacritty
    .config/wireplumber/wireplumber.conf.d
    .config/micro/settings.json
    .config/micro/colorschemes
    .config/dcg/config.toml
    .config/voxtype/config.toml
    .config/voxtype/auto-enter-apps
    .config/systemd/user/dotoold.service.d
    .config/autostart/wezterm.desktop
    .config/autostart/agenda.desktop
    .config/autostart/aiolostimeline.desktop
    .config/autostart/buildqueue.desktop
    .config/systemd/user/plasma-kwin_wayland.service.d
    .config/systemd/user/session.slice.d
    .config/systemd/user/plasma-powerdevil.service.d
    .config/systemd/user/xdg-desktop-portal.service.d
    .config/systemd/user/app.slice.d
    '.config/systemd/user/app-chrome\x2dpersonal@.service.d'
    '.config/systemd/user/app-org.fooyin.fooyin@.service.d'
    .local/share/kwin/scripts/pin-to-monitor
    .local/share/kwin/scripts/keep-on-screen
    .local/share/plasma/plasmoids/org.oysteinkrog.agenda
    .local/share/plasma/plasmoids/org.oysteinkrog.aiolostimeline
    .local/share/plasma/plasmoids/org.oysteinkrog.buildqueue
    .local/share/applications/org.wezfurlong.wezterm.desktop
    .local/share/applications/com.dicklesworthstone.frankenterm.desktop
    .local/share/icons/hicolor/scalable/apps/com.dicklesworthstone.frankenterm.svg
    .local/bin/frankenterm
    .local/bin/frankenterm-remote
    .local/bin/frankenterm-launchers
    .local/bin/chrome-personal
    .local/bin/chrome-work
    .local/bin/chrome-profile-icon
    .local/bin/herdr-open-url
    .local/share/applications/chrome-personal.desktop
    .local/share/applications/chrome-work.desktop
    .local/share/applications/office-rdp.desktop
    .local/share/applications/home-rdp.desktop
    .local/share/applications/foobar2000.desktop
    .local/share/applications/foobar2000-back.desktop
    .local/share/applications/foobar2000-next.desktop
    .local/share/applications/foobar2000-playpause.desktop
    .local/share/applications/foobar2000-random.desktop
    .local/share/applications/org.fooyin.fooyin.desktop
    .local/share/applications/fooyin-old.desktop
    .local/share/icons/hicolor/256x256/apps/foobar2000.png
    .local/bin/foobar2000
    .local/bin/music-control
    .local/bin/fooyin-experimental
    .local/bin/fooyin-theme-sync
    .config/systemd/user/fooyin-theme-sync.path
    .config/systemd/user/fooyin-theme-sync.service
    .config/systemd/user/shader-wallpaper-theme-sync.path
    .config/systemd/user/shader-wallpaper-theme-sync.service
    .local/bin/streamcam-mic-enable
    .local/bin/streamcam-mic-resume-watch
    .local/bin/audio-stall-watchdog
    .local/bin/mic-kick
    .local/bin/cass-maintenance.sh
    .local/bin/cass
    .local/bin/cass-memcheck
    .config/environment.d/cass.conf
    .config/environment.d/motioncatalyst-wine.conf
    .config/environment.d/herdr-fonts.conf
    .config/environment.d/10-user-path.conf
    .cargo/config.toml
  )
  for item in "${linux_items[@]}"; do
    link_one "$dir/$item" "$HOME/$item"
  done

  # One global rule file for every harness: Codex and opencode read these links, and
  # ~/.claude/CLAUDE.md imports agents/AGENTS.md with an @ line.
  link_one "$dir/agents/AGENTS.md" "$HOME/.codex/AGENTS.md"
  link_one "$dir/agents/AGENTS.md" "$HOME/.config/opencode/AGENTS.md"

  # Per-machine files from the machine profile in the private Life repo (see setup/lib.sh).
  host="${DOTFILES_HOST:-$(hostnamectl hostname 2>/dev/null || cat /etc/hostname)}"
  host_dir="${DOTFILES_HOSTS:-$HOME/projects/life/setup/machines}/$host"
  if [ -d "$host_dir/pipewire" ]; then
    echo ""
    echo "=== Linking PipeWire filter-chain files for $host ==="
    for conf in "$host_dir/pipewire"/*.conf; do
      [ -e "$conf" ] || continue
      link_one "$conf" "$HOME/.config/pipewire/filter-chain.conf.d/$(basename "$conf")"
    done
  fi
  # romklang (virtual surround and headphone EQ, github.com/oysteinkrog/romklang).
  # Life's setup/work-repos.sh clones it to ~/projects/romklang.
  if [ -x "$HOME/projects/romklang/install.sh" ]; then
    echo ""
    echo "=== Linking romklang ==="
    "$HOME/projects/romklang/install.sh"
    # Tracked headphone FIR filters (KZ ZSX AutoEq).
    link_one "$dir/.config/romklang-fir" "$HOME/.config/romklang/fir"
  fi
  if [ -f "$host_dir/romklang.json" ]; then
    echo ""
    echo "=== Linking the romklang defaults for $host ==="
    # Output device, HRIR and headphone EQ romklang starts from (state.json overrides).
    link_one "$host_dir/romklang.json" "$HOME/.config/romklang/defaults.json"
  fi
  if [ -f "$host_dir/agents.md" ]; then
    echo ""
    echo "=== Linking the agent machine notes for $host ==="
    # Machine facts for agents (data corpora, paths). ~/.claude/CLAUDE.md imports this link;
    # other harnesses read it by hand (agents/AGENTS.md says when).
    link_one "$host_dir/agents.md" "$HOME/.config/agent-machine/AGENTS.md"
  fi
  if [ -f "$host_dir/voxtype.toml" ]; then
    echo ""
    echo "=== Linking the voxtype settings for $host ==="
    # Read over .config/voxtype/config.toml (voxtype's config.d overlays).
    link_one "$host_dir/voxtype.toml" "$HOME/.config/voxtype/config.d/50-host.toml"
  fi

  echo ""
  echo "=== Linking tools into ~/.local/bin (native Linux) ==="
  # Claude Code hooks call dcg by bare name, and Claude may start without ~/bin on PATH.
  mkdir -p "$HOME/.local/bin"
  if [ -e "$dir/bin/dcg" ]; then
    if [ -e "$HOME/.local/bin/dcg" ] && [ ! -L "$HOME/.local/bin/dcg" ]; then
      mv "$HOME/.local/bin/dcg" "$olddir/local-bin-dcg"
      echo "  backed up .local/bin/dcg"
    fi
    ln -sfn "$dir/bin/dcg" "$HOME/.local/bin/dcg"
    echo "  .local/bin/dcg -> $dir/bin/dcg"
  else
    echo "  bin/dcg not found (it is not in git), skipping. Install dcg into bin/ and run again."
  fi
fi

echo ""
echo "=== Activating dotfiles repo hooks ==="
if [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; then
  git -C "$dir" config core.hooksPath .git_template/hooks
  echo "  core.hooksPath -> .git_template/hooks (secret-guard active)"
fi

echo ""
echo "=== Done ==="
