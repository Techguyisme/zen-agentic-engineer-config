#!/usr/bin/env bash
# ==============================================================================
# Script: statusline.sh
# Purpose: Claude Code statusLine renderer — model | git branch (+worktree) |
#          context bar. Reads the cache written by statusline-daemon.sh for a
#          true ~2s refresh cadence; computes inline as fallback when the
#          cache is stale or missing.
#
# Usage: statusline.sh   (Claude Code pipes the statusLine JSON on stdin;
#                         prints exactly one rendered line on stdout)
#
# Examples:
#   printf '%s' "$STATUSLINE_JSON" | statusline.sh
#
# Author: tech
# Date: 2026-08-31
# Version: 1.1.0
# ==============================================================================

# Safety settings. errexit is ON deliberately, paired with an explicit
# fallback on every fallible command below: a statusline must degrade to a
# partial line, never exit non-zero mid-render (Claude Code would show a
# blank footer). If you add a command that can fail, give it a fallback.
set -euo pipefail
IFS=$'\n\t'

# ==============================================================================
# GLOBAL VARIABLES
# ==============================================================================
CACHE_DIR="$HOME/.claude"
CACHE_FILE="$CACHE_DIR/.statusline.cache"
INPUT_FILE="$CACHE_DIR/.statusline.input"
STALE_AFTER=3   # seconds a cached line stays servable

# ==============================================================================
# FUNCTIONS
# ==============================================================================

# Render one statusline from the raw JSON payload. Every extraction has a
# default so malformed/empty input still yields a printable line.
compute_line() {
  local input="$1"
  local model_name cwd used ctx_max pct_pre
  model_name=$(printf '%s' "$input" | jq -r '.model.display_name // "claude"' 2>/dev/null) || model_name="claude"
  # jq on EMPTY stdin exits 0 with no output — catch the blank, too.
  if [ -z "$model_name" ]; then model_name="claude"; fi
  cwd=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty' 2>/dev/null) || cwd=""
  # Authoritative context-window data populated by Claude Code (v2.0.65+).
  # used_percentage is precomputed; total_input/output_tokens reflect the
  # current in-context tokens. Both are null/0 until the first API call
  # completes, then populate after every assistant turn.
  # NOTE: current_usage is an OBJECT (input_tokens, output_tokens, cache_*),
  # not a scalar — do NOT try to use it directly in arithmetic.
  ctx_max=$(printf '%s' "$input" | jq -r '.context_window.context_window_size // 200000' 2>/dev/null) || ctx_max=200000
  used=$(printf '%s' "$input" | jq -r '(.context_window.total_input_tokens // 0) + (.context_window.total_output_tokens // 0)' 2>/dev/null) || used=0
  pct_pre=$(printf '%s' "$input" | jq -r '.context_window.used_percentage // empty' 2>/dev/null) || pct_pre=""
  # Non-numeric answers (jq echoing part of a broken payload) → defaults.
  case "$ctx_max" in *[!0-9]*|"") ctx_max=200000 ;; esac
  case "$used"    in *[!0-9]*|"") used=0 ;; esac

  # --- model slug: strip "Claude " prefix and any "(...)" suffix, lowercase, space->dash ---
  local slug
  slug=$(printf '%s' "$model_name" | awk '
    {
      n = $0
      sub(/[[:space:]]*\([^)]*\)[[:space:]]*$/, "", n)   # drop trailing (...)
      sub(/^[Cc]laude[[:space:]]+/, "", n)
      n = tolower(n)
      gsub(/[[:space:]]+/, "-", n)
      print n
    }') || slug="claude"

  # --- git segment ---
  local git_seg=""
  if [ -n "$cwd" ] && git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    local branch gd cd_path
    branch=$(git -C "$cwd" branch --show-current 2>/dev/null) || branch=""
    if [ -z "$branch" ]; then
      branch=$(git -C "$cwd" rev-parse --short HEAD 2>/dev/null) || branch=""
    fi
    gd=$(git -C "$cwd" rev-parse --git-dir 2>/dev/null) || gd=""
    cd_path=$(git -C "$cwd" rev-parse --git-common-dir 2>/dev/null) || cd_path=""
    # Normalize to absolute for comparison
    case "$gd" in /*|"") ;; *) gd="$cwd/$gd";; esac
    case "$cd_path" in /*|"") ;; *) cd_path="$cwd/$cd_path";; esac
    # Canonicalize (resolve ".." and symlinks) before comparing: from a repo
    # SUBDIRECTORY git answers --git-dir absolute but --git-common-dir
    # relative ("../.git"), so the raw strings differ for the same directory
    # and the main checkout gets misread as a worktree ("+wt:.git"). Both
    # paths are directories, so cd + pwd -P canonicalizes without needing
    # realpath. On any canonicalization failure, fall back to no worktree
    # tag rather than a wrong one.
    gd=$(cd "$gd" 2>/dev/null && pwd -P) || gd=""
    cd_path=$(cd "$cd_path" 2>/dev/null && pwd -P) || cd_path=""
    git_seg="$branch"
    if [ -n "$gd" ] && [ -n "$cd_path" ] && [ "$gd" != "$cd_path" ]; then
      local wt
      wt=$(basename "$gd") || wt=""
      if [ -n "$wt" ]; then
        git_seg="$branch +wt:$wt"
      fi
    fi
  fi

  # --- context bar ---
  if [ "$ctx_max" -le 0 ]; then
    ctx_max=200000
  fi
  local pct
  if [ -n "$pct_pre" ]; then
    pct=$(awk -v p="$pct_pre" 'BEGIN { printf("%d", p + 0.5) }') || pct=0
  else
    pct=$(( used * 100 / ctx_max ))
  fi
  case "$pct" in *[!0-9-]*|"") pct=0 ;; esac
  if [ "$pct" -gt 100 ]; then pct=100; fi
  if [ "$pct" -lt 0 ]; then pct=0; fi
  local filled=$(( pct * 20 / 100 ))
  if [ "$filled" -gt 20 ]; then filled=20; fi
  local empty=$(( 20 - filled ))
  local bar=""
  local i
  for ((i=0; i<filled; i++)); do bar="${bar}█"; done
  for ((i=0; i<empty;  i++)); do bar="${bar}░"; done

  local used_s max_s
  used_s=$(fmt_k "$used")
  max_s=$(fmt_k "$ctx_max")
  # used_percentage is measured against Claude Code's auto-compact window, not
  # against context_window_size (2026-12-09: 250k tokens in a 1000k window
  # reported 63%), so the token fraction would contradict it and is left out:
  # the percent alone says how much is used before auto-compact.
  # Only the inline fallback percent is the fraction itself.
  local ctx_seg
  if [ -n "$pct_pre" ]; then
    ctx_seg=$(printf '[%s] %d%% used' "$bar" "$pct")
  else
    ctx_seg=$(printf '[%s] %d%% (%s/%s)' "$bar" "$pct" "$used_s" "$max_s")
  fi

  if [ -n "$git_seg" ]; then
    printf '%s  │  %s  │  %s\n' "$slug" "$git_seg" "$ctx_seg"
  else
    printf '%s  │  %s\n' "$slug" "$ctx_seg"
  fi
}

# 1234 -> "1k", 999 -> "999". Non-numeric input renders as 0.
fmt_k() {
  local n="$1"
  case "$n" in *[!0-9]*|"") n=0 ;; esac
  if [ "$n" -ge 1000 ]; then
    awk -v n="$n" 'BEGIN { printf("%.0fk", n/1000) }'
  else
    printf '%d' "$n"
  fi
}

file_mtime() {
  # GNU stat first (Linux), then BSD stat (macOS).
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0
}

main() {
  local input
  input="$(cat)" || input=""

  # Stash latest stdin FIRST so the daemon always has current input, and so
  # cache freshness can be measured against this file's mtime. Only rewrite
  # when the payload actually changed — otherwise an unchanged input would
  # keep bumping mtime and permanently invalidate the cache.
  mkdir -p "$CACHE_DIR" 2>/dev/null || true
  if [ ! -f "$INPUT_FILE" ] || [ "$input" != "$(cat "$INPUT_FILE" 2>/dev/null || true)" ]; then
    printf '%s' "$input" >"$INPUT_FILE" 2>/dev/null || true
  fi

  # Prefer fresh cache if available AND newer than the latest input we've seen.
  # If input changed (e.g. after /clear or a new assistant turn), the input file
  # is newer than the cache, so we fall through and recompute immediately.
  local cache_mtime input_mtime now age
  if [ -f "$CACHE_FILE" ] && [ -s "$CACHE_FILE" ]; then
    cache_mtime=$(file_mtime "$CACHE_FILE")
    input_mtime=$(file_mtime "$INPUT_FILE")
    now=$(date +%s) || now=0
    age=$(( now - cache_mtime ))
    if [ "$age" -le "$STALE_AFTER" ] && [ "$cache_mtime" -ge "$input_mtime" ]; then
      cat "$CACHE_FILE"
      return 0
    fi
  fi

  # Fallback: compute inline (also seeds the cache for the daemon)
  local line
  line=$(compute_line "$input") || line=""
  printf '%s\n' "$line" | tee "$CACHE_FILE" >/dev/null 2>&1 || true
  printf '%s\n' "$line"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then main "$@"; fi
