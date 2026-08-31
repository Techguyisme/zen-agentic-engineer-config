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
#         hook; hook stdin is drained so the hook pipe never blocks.
#         "__loop" is an internal verb: the refresh loop re-invokes this
#         script under that argv so orphaned loops are identifiable in ps
#         and swept by start/stop — the pid file only ever tracks one.)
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

# The refresh loop itself. Runs re-invoked as "statusline-daemon.sh __loop"
# so every live loop is identifiable (and sweepable) by its argv.
run_loop() {
  while true; do
    if [ -s "$INPUT_FILE" ]; then
      # Bypass the cache-read fast path: invoke compute by removing/staling cache,
      # then call statusline.sh which writes a fresh cache file.
      rm -f "$CACHE_FILE" 2>/dev/null || true
      "$STATUSLINE" <"$INPUT_FILE" >/dev/null 2>&1 || true
    fi
    sleep 2
  done
}

# Kill every __loop process except the tracked keeper (empty keeper = kill
# all). This is what prevents orphan accumulation: the pid file only ever
# remembers one loop, but a deleted pid file / crashed session could leave
# extras running — one shared cache only needs one refresher.
sweep_orphans() {
  local keeper="${1:-}"
  local pids p
  pids=$(pgrep -f "statusline-daemon.sh __loop" 2>/dev/null) || pids=""
  printf '%s\n' "$pids" | while read -r p; do
    if [ -n "$p" ] && [ "$p" != "$keeper" ]; then
      kill "$p" 2>/dev/null || true
    fi
  done
}

start() {
  mkdir -p "$CACHE_DIR" 2>/dev/null || true
  local pid=""
  if [ -f "$PID_FILE" ]; then
    pid=$(cat "$PID_FILE" 2>/dev/null) || pid=""
  fi
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    sweep_orphans "$pid"   # already running — just clear any strays
    return 0
  fi
  "$SCRIPT_DIR/statusline-daemon.sh" __loop >/dev/null 2>&1 &
  pid="$!"
  echo "$pid" >"$PID_FILE" 2>/dev/null || true
  disown 2>/dev/null || true
  sweep_orphans "$pid"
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
  sweep_orphans ""   # no keeper: stop means no loop survives
}

main() {
  case "${1:-start}" in
    start) start ;;
    stop)  stop  ;;
    restart) stop; start ;;
    __loop) run_loop ;;   # internal — never returns
    *) echo "usage: $0 {start|stop|restart}" >&2; exit 2 ;;
  esac

  # Read and discard hook stdin so Claude Code's hook pipe doesn't block
  cat >/dev/null 2>&1 || true
  exit 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then main "$@"; fi
