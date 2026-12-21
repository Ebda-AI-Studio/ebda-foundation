#!/usr/bin/env bash
# always-loaded-cap.sh - hard byte cap on every always-loaded instruction file (canon D01-006, register Decision 3).
# Measures (bytes, never edits a file):
#   $HOME/.claude/CLAUDE.md                                  cap ALWAYS_LOADED_CAP_CLAUDE  (default 16384)
#   <global memory dir>/MEMORY.md                            cap ALWAYS_LOADED_CAP_MEMORY  (default 24985 = 24.4 KB, the read limit)
#   every CLAUDE.md under $OS_PROJECTS_DIR (repo roots)      cap ALWAYS_LOADED_CAP_REPO    (default 16384)
#   extra files: ALWAYS_LOADED_EXTRA="path:cap path:cap"     (a path with a space is not supported here)
# The global memory file is $HOME/.claude/projects/<HOME with / -> ->/memory/MEMORY.md (override ALWAYS_LOADED_MEMORY_FILE).
#
# Usage:  always-loaded-cap.sh            print one line per file, exit 1 when any file is over its cap
#         always-loaded-cap.sh --notify   same, plus ONE Telegram per day (notify.sh) while anything is over; always records the status
# A missing file is skipped (a repo without CLAUDE.md is fine). Callers that must not block (memory pipeline) run it as `|| true`.
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/os-state.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-state.sh" 2>/dev/null || true

NOTIFY=0
for a in "$@"; do case "$a" in --notify) NOTIFY=1 ;; *) echo "always-loaded-cap: unknown argument $a" >&2; exit 2 ;; esac; done

CAP_CLAUDE="${ALWAYS_LOADED_CAP_CLAUDE:-16384}"
CAP_MEMORY="${ALWAYS_LOADED_CAP_MEMORY:-24985}"
CAP_REPO="${ALWAYS_LOADED_CAP_REPO:-16384}"
PROJECTS="${OS_PROJECTS_DIR:-}"
MEM_FILE="${ALWAYS_LOADED_MEMORY_FILE:-$HOME/.claude/projects/$(printf '%s' "$HOME" | tr / -)/memory/MEMORY.md}"
STATE="${OS_STATE_DIR:-$HOME/.whisky-os-state}/always-loaded-cap"

# Pending allowlist: a file over its cap whose trim PR is open (the session cannot fix it now) is "warn only", not a failure.
# Sources: env ALWAYS_LOADED_PENDING (space-separated paths) + the file ALWAYS_LOADED_PENDING_FILE
# (default $HOME/.claude/always-loaded-pending.txt: one path per line, "# PR url" notes after the path). Remove a line when its PR merges.
PENDING_FILE="${ALWAYS_LOADED_PENDING_FILE:-$HOME/.claude/always-loaded-pending.txt}"
PENDING=" ${ALWAYS_LOADED_PENDING:-} "
if [ -f "$PENDING_FILE" ]; then
  while IFS= read -r pl; do pl="${pl%%#*}"; pl="${pl%"${pl##*[![:space:]]}"}"; [ -n "$pl" ] && PENDING="$PENDING$pl "; done < "$PENDING_FILE"
fi
over=(); pend=(); n=0
check() { # <file> <cap>
  [ -f "$1" ] || return 0
  local sz; sz="$(wc -c < "$1" | tr -d ' ')"; n=$((n+1))
  if [ "$sz" -gt "$2" ] && [[ "$PENDING" == *" $1 "* ]]; then
    printf 'PEND  %s: %s bytes, cap %s (+%s) - trim PR pending, warn only\n' "$1" "$sz" "$2" "$((sz-$2))"; pend+=("$1")
  elif [ "$sz" -gt "$2" ]; then
    printf 'OVER  %s: %s bytes, cap %s (+%s)\n' "$1" "$sz" "$2" "$((sz-$2))"; over+=("$1 $sz/$2")
  else
    printf 'ok    %s: %s bytes, cap %s\n' "$1" "$sz" "$2"
  fi
}

check "$HOME/.claude/CLAUDE.md" "$CAP_CLAUDE"
check "$MEM_FILE" "$CAP_MEMORY"
if [ -d "$PROJECTS" ]; then
  while IFS= read -r f; do check "$f" "$CAP_REPO"; done < <(find "$PROJECTS" -maxdepth 6 \
    \( -name node_modules -o -name _worktrees -o -name .claude -o -name graphify-out -o -name .git \) -prune -o -name CLAUDE.md -type f -print 2>/dev/null | sort) # -prune, not -not -path: it must not WALK those folders (median 37 s per stop)
fi
for e in ${ALWAYS_LOADED_EXTRA:-}; do check "${e%:*}" "${e##*:}"; done

if [ "${#over[@]}" -eq 0 ]; then
  echo "always-loaded-cap: $n file(s) checked, ${#pend[@]} pending trim PR (warn only), none enforced-over"
  command -v write_status >/dev/null 2>&1 && write_status "always-loaded-cap" "true" "$n always-loaded files within caps"
  exit 0
fi
msg="${#over[@]} always-loaded file(s) over the byte cap (D01-006): $(printf '%s; ' ${over[@]+"${over[@]}"})"
echo "always-loaded-cap: $msg" >&2
command -v write_status >/dev/null 2>&1 && write_status "always-loaded-cap" "warn" "$msg"
if [ "$NOTIFY" = 1 ]; then
  mkdir -p "$STATE" 2>/dev/null; stamp="$STATE/notified-$(date +%Y-%m-%d)"
  if [ ! -f "$stamp" ]; then
    if "$HERE/notify.sh" "Always-loaded file over its byte cap" "$msg" "Trim the file (move detail to an on-demand file); the guard never edits it."; then : > "$stamp"; fi
  fi
fi
exit 1
