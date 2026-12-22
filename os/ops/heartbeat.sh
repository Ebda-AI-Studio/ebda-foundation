#!/usr/bin/env bash
# heartbeat.sh (AHMAD-RETRO-1222 #6): an agent proves it is alive. Call it at EVERY step (after each push, each check, each wait).
#   heartbeat.sh <session> <role> ["what I am doing"]      -> ~/.claude/handoff/<session>-<role>.heartbeat
#   heartbeat.sh <session> <role> done ["summary"]         -> marks the role finished (the checker stops alarming on it)
# <session> = the controller session prefix (e.g. df18deab); <role> = builder7 | browser-verifier | evidence-verifier | reviewer | ...
# The file's mtime is the signal; its content is "<epoch> <iso> <note>". liveness-check.sh reads them.
# Convention for builders: heartbeat + `git push` together at every step, so a dead builder loses at most one step of work.
set -u
sess="${1:-}"; role="${2:-}"; shift 2 2>/dev/null || true
case "$sess$role" in ''|*[!A-Za-z0-9._-]*) echo "usage: heartbeat.sh <session> <role> [note|done [summary]]" >&2; exit 2 ;; esac
[ -n "$sess" ] && [ -n "$role" ] || { echo "usage: heartbeat.sh <session> <role> [note|done [summary]]" >&2; exit 2; }
dir="${HEARTBEAT_DIR:-$HOME/.claude/handoff}"
mkdir -p "$dir"
note="$*"
f="$dir/$sess-$role.heartbeat"
tmp="$f.$$"
printf '%s %s %s\n' "$(date +%s)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${note:-alive}" > "$tmp" && mv "$tmp" "$f"
