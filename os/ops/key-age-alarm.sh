#!/usr/bin/env bash
# key-age-alarm.sh - alarm when a secret is older than its rotation age (canon D09-007, Decision 34): payment / whatsapp / signing 6 months, others 12.
# Reads a NON-SECRET inventory (names + dates only; never a value) kept OFF every repo: KEY_INVENTORY (default $HOME/.ebda/secret-inventory.json).
# Format and a fake example: os/config/secret-inventory/ (README.md + secret-inventory.example.json).
# Age = days since max(created, rotated). Optional: KEY_AGE_WRANGLER_DIRS="dir dir" runs `wrangler secret list --format json` (NAMES only) in each
# dir and reports a Worker secret that has no inventory entry. KEY_AGE_NOW=YYYY-MM-DD pins "today" (tests).
# Usage: key-age-alarm.sh [--notify]   exit 1 when anything is overdue / missing / unreadable / unchecked (empty or non-object inventory, future date, unknown category, wrangler failure); --notify sends ONE Telegram per day per distinct finding set.
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/os-state.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-state.sh" 2>/dev/null || true
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

NOTIFY=0
for a in "$@"; do case "$a" in --notify) NOTIFY=1 ;; *) echo "key-age-alarm: unknown argument $a" >&2; exit 2 ;; esac; done
INV="${KEY_INVENTORY:-$HOME/.ebda/secret-inventory.json}"
STATE="${OS_STATE_DIR:-$HOME/.whisky-os-state}/key-age-alarm"

findings=""
if [ ! -f "$INV" ]; then
  findings="inventory missing: $INV (copy os/config/secret-inventory/secret-inventory.example.json there and fill in names + dates)"$'\n'
  names=""
else
  out="$(python3 - "$INV" <<'PY'
import json, os, sys, datetime
try:
    inv = json.load(open(sys.argv[1]))
    items = inv["secrets"]
    assert isinstance(items, list)
except Exception as e:
    print("ERR\tinventory unreadable or not {\"secrets\":[...]}: %s" % e); sys.exit(0)
if not items:
    print("ERR\tinventory has no secrets: an empty list checks nothing"); sys.exit(0)
now = os.environ.get("KEY_AGE_NOW")
today = datetime.date.fromisoformat(now) if now else datetime.date.today()
short = {"payment", "whatsapp", "signing"}
known = short | {"other"}
seen = set()
for i, s in enumerate(items):
    if not isinstance(s, dict):
        print("ERR\tinventory entry %d is not an object (content not shown: it may be a secret value)" % i); continue
    name = s.get("name")
    if not isinstance(name, str) or not name.strip():
        print("ERR\tinventory entry %d has no name" % i); continue
    if name in seen:
        print("ERR\t%s: duplicate inventory name (entry %d): the second entry hides the first" % (name, i)); continue
    seen.add(name)
    try:
        ds = [datetime.date.fromisoformat(x) for x in (s.get("created"), s.get("rotated")) if x]
        d = max(ds)
    except Exception:
        print("ERR\t%s: created/rotated missing or not YYYY-MM-DD" % name); continue
    cat = str(s.get("category", "")).strip().lower()
    age = (today - d).days
    print("NAME\t%s" % name)
    if age < 0:
        print("ERR\t%s: created/rotated is %d day(s) in the future (%s): the age cannot be trusted" % (name, -age, d)); continue
    if cat and cat not in known:
        print("ERR\t%s: unknown category %r (use payment, whatsapp, signing or other); judged at the 180-day rule until fixed" % (name, cat))
        limit = 180
    else:
        limit = 180 if cat in short else 365
    if age > limit:
        print("OLD\t%s (%s): %d days old, rotate at %d" % (name, cat or "other", age, limit))
PY
)"
  names="$(printf '%s\n' "$out" | awk -F'\t' '$1=="NAME"{print $2}')"
  findings="$(printf '%s\n' "$out" | awk -F'\t' '$1=="OLD"||$1=="ERR"{print $2}')"
  [ -n "$findings" ] && findings="$findings"$'\n'
fi

if [ -n "${KEY_AGE_WRANGLER_DIRS:-}" ]; then
  WRANGLER="${KEY_AGE_WRANGLER_BIN:-wrangler}"   # override only for tests
  if ! command -v "$WRANGLER" >/dev/null 2>&1; then
    findings="${findings}KEY_AGE_WRANGLER_DIRS is set but wrangler is not installed: Worker secrets were NOT checked"$'\n'
  else
    for d in $KEY_AGE_WRANGLER_DIRS; do
      raw="$(cd "$d" 2>/dev/null && "$WRANGLER" secret list --format json 2>/dev/null)" || raw=""
      listed="$(printf '%s' "$raw" | python3 -c 'import json,sys
for s in json.load(sys.stdin): print(s["name"])' 2>/dev/null)" || listed=""
      if [ -z "$raw" ] || ! printf '%s' "$raw" | python3 -c 'import json,sys; assert isinstance(json.load(sys.stdin), list)' 2>/dev/null; then
        findings="${findings}wrangler secret list failed or was unreadable in $d: its Worker secrets were NOT checked"$'\n'
        continue
      fi
      for s in $listed; do
        grep -qxF "$s" <<<"$names" || findings="${findings}Worker secret $s ($(basename "$d")) has no entry in the inventory"$'\n'
      done
    done
  fi
fi

if [ -z "$findings" ]; then
  echo "key-age-alarm: every inventoried secret is inside its rotation age"
  command -v write_status >/dev/null 2>&1 && write_status "key-age-alarm" "true" "all secrets within rotation age"
  exit 0
fi
printf 'key-age-alarm:\n%s' "$findings" >&2
command -v write_status >/dev/null 2>&1 && write_status "key-age-alarm" "warn" "$(printf '%s' "$findings" | grep -c .) secret finding(s)"
if [ "$NOTIFY" = 1 ]; then
  mkdir -p "$STATE" 2>/dev/null; stamp="$STATE/notified-$(date +%Y-%m-%d)"
  if [ ! -f "$stamp" ]; then
    if "$HERE/notify.sh" "Secret rotation due" "$findings" "Canon D09-007: rotate with overlap (new, deploy, verify, revoke old), then update the inventory date."; then : > "$stamp"; fi
  fi
fi
exit 1
