#!/usr/bin/env bash
# action-table-approve.sh - Ahmad's approval of ONE queued action (canon D02-015, M19). Run from his OWN terminal:
#   action-table-approve.sh <action-id> "<his words>"
# Writes `id <TAB> base64(quote) <TAB> HMAC-SHA256(key, id + newline + quote)` to $ACTION_TABLE_DIR/approved.tsv (default ~/.claude/action-table/),
# creating the 600-mode key on first use. Refuses without a TTY (a tool call has none) unless ACTION_TABLE_APPROVE_NOTTY=1 (tests only), refuses an
# id that is not in the approvals-queue file, and refuses an empty quote. The action-table hook denies any tool call that runs this script or touches
# that directory, and verifies the MAC before letting the exact action through. The key and the quote are never printed.
set -uo pipefail
id="${1:-}"; shift || true; quote="$*"
[ -n "$id" ] && [ -n "${quote// /}" ] || { echo "usage: action-table-approve.sh <action-id> \"<Ahmad's words>\"" >&2; exit 2; }
if [ ! -t 0 ] && [ "${ACTION_TABLE_APPROVE_NOTTY:-}" != 1 ]; then echo "action-table-approve: needs a terminal (run it yourself, not through a tool call)" >&2; exit 2; fi
DIR="${ACTION_TABLE_DIR:-$HOME/.claude/action-table}"
QUEUE="${ACTION_TABLE_QUEUE:-$HOME/.claude/handoff/approvals-queue.md}"
grep -qF "<!-- id:$id -->" "$QUEUE" 2> /dev/null || { echo "action-table-approve: id $id is not in $QUEUE" >&2; exit 1; }
umask 077; mkdir -p "$DIR"
ID="$id" QUOTE="$quote" DIR="$DIR" python3 -I -c '
import base64, hashlib, hmac, os, secrets
d = os.environ["DIR"]; kf = os.path.join(d, "action-table.key")
if not os.path.exists(kf):
    fd = os.open(kf, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600); os.write(fd, secrets.token_hex(32).encode()); os.close(fd)
key = open(kf, "rb").read().strip()
i, q = os.environ["ID"], os.environ["QUOTE"]
mac = hmac.new(key, ("%s\n%s" % (i, q)).encode(), hashlib.sha256).hexdigest()
with open(os.path.join(d, "approved.tsv"), "a") as f:
    f.write("%s\t%s\t%s\n" % (i, base64.b64encode(q.encode()).decode(), mac))
' || exit 1
echo "approved $id"
