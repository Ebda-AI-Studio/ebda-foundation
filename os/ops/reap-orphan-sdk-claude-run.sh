#!/usr/bin/env bash
# Hourly launchd entry (job reap-orphan-sdk-claude, REAPER-HOURLY-1221): run the reaper with --apply and append ONE count line per run to
# ~/.claude/logs/reap-orphan-sdk-claude.log. Stop file: ~/.claude/stop/reap-orphan-sdk-claude.stop (present = the run only logs "stopped").
set -uo pipefail
case "${1:-}" in -h|--help) sed -n 2,3p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac # never kill on a help request
HERE="$(cd "$(dirname "$0")" && pwd)"
LOG="$HOME/.claude/logs/reap-orphan-sdk-claude.log"
STOP="$HOME/.claude/stop/reap-orphan-sdk-claude.stop"
mkdir -p "$(dirname "$LOG")" "$(dirname "$STOP")"
ts="$(date -u +%Y-%m-%dT%H:%MZ)"
if [ -e "$STOP" ]; then echo "$ts stopped (stop file present)" >> "$LOG"; exit 0; fi
out="$(bash "$HERE/reap-orphan-sdk-claude.sh" --apply 2>&1)"
echo "$ts $(tail -1 <<<"$out")" >> "$LOG"
grep '^orphan:' <<<"$out" >> "$LOG" || true
exit 0
