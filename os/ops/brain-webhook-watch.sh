#!/usr/bin/env bash
# brain-webhook-watch.sh - keep the Telegram bot's webhook set so card taps reach the brain (docs/ops/brain-webhook-watch.md).
# Something outside this Mac (a second client polling the same bot deletes the webhook) empties it now and then, 2026-12-21.
# Every 5 min (launchd brain-webhook-watch): read /api/telegram/webhook/info; if url is empty, POST /api/telegram/webhook/set and
# tell the owner. Never prints a token (brain-call.sh). Exit 0 ok/fixed, 1 could not fix, 2 brain unreachable.
set -uo pipefail
case "${1:-}" in -h|--help) sed -n 2,5p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; esac
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/os-config.sh
. "$HERE/lib/os-config.sh" 2>/dev/null && os_config_load 2>/dev/null || true
# shellcheck source=lib/brain-call.sh
. "$HERE/lib/brain-call.sh"
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
url_of() { python3 -I -c 'import json,sys
try: print((json.load(sys.stdin).get("info") or {}).get("url") or "")
except Exception: print("ERR")'; }

info="$(brain_call GET /api/telegram/webhook/info 2>/dev/null)" || { echo "$(ts) brain unreachable"; exit 2; }
url="$(printf '%s' "$info" | url_of)"
[ "$url" = "ERR" ] && { echo "$(ts) unreadable info"; exit 2; }
[ -n "$url" ] && exit 0

echo "$(ts) webhook EMPTY -> re-setting"
brain_call POST /api/telegram/webhook/set >/dev/null 2>&1
url="$(brain_call GET /api/telegram/webhook/info 2>/dev/null | url_of)"
if [ -n "$url" ] && [ "$url" != "ERR" ]; then
  echo "$(ts) webhook restored"
  "$HERE/brain-send.sh" text "Bot webhook was wiped and is restored (watchdog). If you tapped a card in the last few minutes, tap it again." >/dev/null 2>&1 || true
  exit 0
fi
echo "$(ts) webhook re-set FAILED"
"$HERE/brain-send.sh" text "Bot webhook is down and the watchdog could not restore it; card taps will not work until fixed." >/dev/null 2>&1 || true
exit 1
