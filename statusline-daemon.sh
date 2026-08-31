#!/usr/bin/env bash
# ==============================================================================
# Script: statusline-daemon.sh
# Purpose: Background updater that keeps ~/.claude/.statusline.cache fresh
#          every 2s, so the Claude Code statusLine renders with a true ~2s
#          cadence. Re-uses the compute logic from statusline.sh by invoking
#          it with the cached stdin payload.
#
# Usage: statusline-daemon.sh {start|stop|restart}
#        (started by the Claude Code SessionStart hook, stopped by the Stop
#         hook; hook stdin is drained so the hook pipe never blocks)
#
# Examples:
#   statusline-daemon.sh start
#   statusline-daemon.sh stop
#
# Author: tech
# Date: 2026-08-31
# Version: 1.1.0
# ==============================================================================

# Safety settings. errexit is ON deliberately, with every fallible command
# guarded: this script runs as a Claude Code hook and must always exit 0 —
# a non-zero hook exit surfaces an error in the session for what is only a
# cosmetic statusline refresher.
set -euo pipefail
IFS=$'\n\t'

# ==============================================================================
# GLOBAL VARIABLES
# ==============================================================================
CACHE_DIR="$HOME/.claude"
CACHE_FILE="$CACHE_DIR/.statusline.cache"
INPUT_FILE="$CACHE_DIR/.statusline.input"
PID_FILE="$CACHE_DIR/.statusline.pid"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATUSLINE="$SCRIPT_DIR/statusline.sh"

# ==============================================================================
# FUNCTIONS
# ==============================================================================

start() {
  mkdir -p "$CACHE_DIR" 2>/dev/null || true
  local pid=""
  if [ -f "$PID_FILE" ]; then
    pid=$(cat "$PID_FILE" 2>/dev/null) || pid=""
  fi
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    return 0   # already running
  fi
  (
    while true; do
      if [ -s "$INPUT_FILE" ]; then
        # Bypass the cache-read fast path: invoke compute by removing/staling cache,
        # then call statusline.sh which writes a fresh cache file.
        rm -f "$CACHE_FILE" 2>/dev/null || true
        "$STATUSLINE" <"$INPUT_FILE" >/dev/null 2>&1 || true
      fi
      sleep 2
    done
  ) >/dev/null 2>&1 &
  echo "$!" >"$PID_FILE" 2>/dev/null || true
  disown 2>/dev/null || true
}

stop() {
  local pid=""
  if [ -f "$PID_FILE" ]; then
    pid=$(cat "$PID_FILE" 2>/dev/null) || pid=""
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
    fi
    rm -f "$PID_FILE" 2>/dev/null || true
  fi
}

main() {
  case "${1:-start}" in
    start) start ;;
    stop)  stop  ;;
    restart) stop; start ;;
    *) echo "usage: $0 {start|stop|restart}" >&2; exit 2 ;;
  esac

  # Read and discard hook stdin so Claude Code's hook pipe doesn't block
  cat >/dev/null 2>&1 || true
  exit 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then main "$@"; fi
