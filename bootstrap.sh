#!/usr/bin/env bash
# Idempotent installer/uninstaller for agentic-config (macOS).
#
# install   (default): ensure Homebrew + deps, symlink repo to $HOME/src/agentic-config,
#                      then delegate to install.sh.
# uninstall          : reverse everything install.sh + bootstrap.sh did. Leaves repo
#                      files and brew-installed packages alone.

set -euo pipefail

EXPECTED="$HOME/src/agentic-config"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SETTINGS="$HOME/.claude/settings.json"
ZSHRC="$HOME/.zshrc"
TMUX_DST="$HOME/.tmux.conf"

say()  { printf '\033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m✗\033[0m %s\n' "$*" >&2; exit 1; }
ts()   { date +%Y%m%d-%H%M%S; }

usage() {
  cat <<EOF
Usage: $0 [install|uninstall]
  install     (default) Install Homebrew deps and wire up agentic-config.
  uninstall   Remove all agentic-config wiring (settings, symlinks, .zshrc line).
              Repo files and brew packages are left intact.
EOF
}

require_macos() {
  [ "$(uname -s)" = "Darwin" ] || die "bootstrap.sh is macOS-only (detected: $(uname -s))"
}

# ----------------------------------------------------------------------------
# install
# ----------------------------------------------------------------------------

cmd_install() {
  require_macos

  # --- Homebrew ---
  if command -v brew >/dev/null 2>&1; then
    say "Homebrew already installed"
  else
    warn "Homebrew not found; installing"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    if [ -x /opt/homebrew/bin/brew ]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [ -x /usr/local/bin/brew ]; then
      eval "$(/usr/local/bin/brew shellenv)"
    fi
    command -v brew >/dev/null 2>&1 || die "Homebrew install completed but 'brew' is still not on PATH"
    say "Homebrew installed"
  fi

  # --- deps ---
  local pkg
  for pkg in git tmux zsh jq; do
    if command -v "$pkg" >/dev/null 2>&1; then
      say "$pkg already installed ($(command -v "$pkg"))"
    else
      warn "$pkg not found; installing via brew"
      brew install "$pkg"
      say "$pkg installed"
    fi
  done

  # --- ensure repo at expected path ---
  mkdir -p "$(dirname "$EXPECTED")"
  if [ -e "$EXPECTED" ] || [ -L "$EXPECTED" ]; then
    local resolved
    resolved="$(cd "$EXPECTED" 2>/dev/null && pwd -P || true)"
    if [ "$resolved" = "$SCRIPT_DIR" ]; then
      say "repo already at $EXPECTED"
    elif [ -L "$EXPECTED" ]; then
      local bak="${EXPECTED}.bak.$(ts)"
      mv "$EXPECTED" "$bak"
      warn "backed up existing symlink $EXPECTED -> $bak"
      ln -s "$SCRIPT_DIR" "$EXPECTED"
      say "symlinked $EXPECTED -> $SCRIPT_DIR"
    else
      die "$EXPECTED exists and is a real directory pointing elsewhere ($resolved). Move or remove it, then re-run."
    fi
  else
    ln -s "$SCRIPT_DIR" "$EXPECTED"
    say "symlinked $EXPECTED -> $SCRIPT_DIR"
  fi

  # --- delegate to install.sh ---
  local installer="$EXPECTED/install.sh"
  [ -x "$installer" ] || chmod +x "$installer"
  say "running $installer"
  "$installer"

  cat <<EOF

Bootstrap complete. Suggested next steps:
  1. exec zsh                          # reload shell
  2. tmux source ~/.tmux.conf          # if tmux is already running
  3. t                                 # launch the 4-pane Claude workspace
EOF
}

# ----------------------------------------------------------------------------
# uninstall
# ----------------------------------------------------------------------------

cmd_uninstall() {
  local stamp; stamp="$(ts)"

  # --- 1. stop daemon ---
  local pid_file="$HOME/.claude/.statusline.pid"
  if [ -f "$pid_file" ]; then
    local pid; pid="$(cat "$pid_file" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      say "stopped statusline daemon (pid $pid)"
    fi
    rm -f "$pid_file"
  else
    say "statusline daemon not running"
  fi

  # --- 2. cache/input files ---
  local removed_cache=0
  for f in "$HOME/.claude/.statusline.cache" "$HOME/.claude/.statusline.input"; do
    if [ -e "$f" ]; then rm -f "$f"; removed_cache=1; fi
  done
  [ $removed_cache -eq 1 ] && say "removed statusline cache files" || say "no statusline cache files to remove"

  # --- 3. clean settings.json ---
  if [ -f "$SETTINGS" ]; then
    if ! command -v jq >/dev/null 2>&1; then
      warn "jq not found; skipping $SETTINGS cleanup"
    else
      local before after
      before="$(cat "$SETTINGS")"
      local tmp; tmp="$(mktemp)"
      jq --arg repo "$EXPECTED" '
        (if (.statusLine.command // "" | contains($repo)) then del(.statusLine) else . end)
        | (if .hooks then
             .hooks.SessionStart = ((.hooks.SessionStart // []) | map(select(((.hooks // []) | map(.command // "") | any(contains($repo))) | not)))
             | .hooks.Stop       = ((.hooks.Stop       // []) | map(select(((.hooks // []) | map(.command // "") | any(contains($repo))) | not)))
             | (if (.hooks.SessionStart // []) == [] then del(.hooks.SessionStart) else . end)
             | (if (.hooks.Stop       // []) == [] then del(.hooks.Stop)       else . end)
             | (if (.hooks // {}) == {} then del(.hooks) else . end)
           else . end)
      ' "$SETTINGS" >"$tmp"
      after="$(cat "$tmp")"
      if [ "$before" = "$after" ]; then
        rm -f "$tmp"
        say "$SETTINGS already clean"
      else
        cp "$SETTINGS" "${SETTINGS}.bak.uninstall.$stamp"
        mv "$tmp" "$SETTINGS"
        say "cleaned $SETTINGS (backup: ${SETTINGS}.bak.uninstall.$stamp)"
      fi
    fi
  else
    say "no $SETTINGS to clean"
  fi

  # --- 4. slash command symlinks ---
  local cleaned_cmds=0
  if [ -d "$HOME/.claude/commands" ]; then
    shopt -s nullglob
    local link target
    for link in "$HOME"/.claude/commands/*; do
      [ -L "$link" ] || continue
      target="$(readlink "$link")"
      case "$target" in
        "$EXPECTED"/*)
          rm -f "$link"
          say "removed symlink $link"
          cleaned_cmds=1
          ;;
      esac
    done
    shopt -u nullglob
  fi
  [ $cleaned_cmds -eq 0 ] && say "no agentic-config slash command symlinks to remove"

  # --- 5. tmux symlink ---
  if [ -L "$TMUX_DST" ]; then
    local tmux_target; tmux_target="$(readlink "$TMUX_DST")"
    case "$tmux_target" in
      "$EXPECTED"/*)
        rm -f "$TMUX_DST"
        say "removed $TMUX_DST symlink (was -> $tmux_target)"
        ;;
      *)
        warn "$TMUX_DST is a symlink but points outside the repo ($tmux_target); leaving alone"
        ;;
    esac
  else
    say "no agentic-config $TMUX_DST symlink to remove"
  fi

  # --- 6. .zshrc source line ---
  if [ -f "$ZSHRC" ] && grep -Eq '^# agentic-config \(tmux/shell helpers\)$|agentic-config/shell\.zsh' "$ZSHRC"; then
    cp "$ZSHRC" "${ZSHRC}.bak.uninstall.$stamp"
    local tmp_zsh; tmp_zsh="$(mktemp)"
    grep -Ev '^# agentic-config \(tmux/shell helpers\)$|agentic-config/shell\.zsh' "$ZSHRC" >"$tmp_zsh"
    mv "$tmp_zsh" "$ZSHRC"
    say "removed agentic-config lines from $ZSHRC (backup: ${ZSHRC}.bak.uninstall.$stamp)"
  else
    say "no agentic-config lines in $ZSHRC"
  fi

  # --- 7. repo symlink ---
  if [ -L "$EXPECTED" ]; then
    local resolved; resolved="$(cd "$EXPECTED" 2>/dev/null && pwd -P || true)"
    if [ "$resolved" = "$SCRIPT_DIR" ]; then
      rm -f "$EXPECTED"
      say "removed symlink $EXPECTED"
    else
      warn "$EXPECTED is a symlink but resolves to $resolved (not this repo at $SCRIPT_DIR); leaving alone"
    fi
  elif [ -e "$EXPECTED" ]; then
    warn "$EXPECTED is a real directory, not a symlink; leaving alone"
  else
    say "no $EXPECTED symlink to remove"
  fi

  cat <<EOF

Uninstall complete. Suggested next steps:
  1. exec zsh                          # reload shell so .zshrc changes take effect
  2. tmux source-file ~/.tmux.conf     # or kill-server; tmux still has agentic-config keybinds loaded in memory
  3. Restart Claude Code               # so the removed statusLine/hooks stop being read

Repo files at $SCRIPT_DIR were not touched.
Brew packages (git/tmux/zsh/jq) were not removed.
EOF
}

# ----------------------------------------------------------------------------
# dispatch
# ----------------------------------------------------------------------------

case "${1:-install}" in
  install)             cmd_install ;;
  uninstall)           cmd_uninstall ;;
  -h|--help|help)      usage ;;
  *)                   usage; exit 2 ;;
esac
