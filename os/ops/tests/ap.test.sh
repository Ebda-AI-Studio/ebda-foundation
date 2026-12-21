#!/usr/bin/env bash
# Test for ap.sh on a fixture queue. Run: bash os/ops/tests/ap.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
Q="$T/queue.md"
entry() { # id ts class rule action
  printf '<!-- id:%s -->\n### %s - %s - %s\n- status: queued\n- decision: d\n- default taken: denied\n- cost if wrong: c\n- action: `%s`\n- session: s1\n- to approve (Ahmad, own terminal): x %s\n\n' "$1" "$2" "$3" "$4" "$5" "$1" >> "$Q"
}
# now = 2026-12-22T12:00:00Z
NOW=$(python3 -I -c 'import calendar,time;print(calendar.timegm(time.strptime("2026-12-22T12:00:00Z","%Y-%m-%dT%H:%M:%SZ")))')
entry aaaa00000001 2026-12-22T10:00:00Z refund refund-script 'node scripts/x.mjs refund-a.test.ts'
entry aaaa00000002 2026-12-22T11:00:00Z refund refund-script 'node scripts/x.mjs refund-a.test.ts'
entry bbbb00000003 2026-12-22T09:00:00Z unresolved-command dynamic-code 'python3 /private/tmp/claude-501/aa/run1.py'
entry cccc00000004 2026-12-19T09:00:00Z money-out inline-concat-network 'curl old thing'
entry dddd00000005 2026-12-22T08:30:00Z money-out payout 'stripe payouts create'
fail=0; n=0
chk() { n=$((n + 1)); if ! printf '%s' "$out" | grep -qE -- "$2"; then echo "FAIL $1 (missing: $2)"; fail=$((fail + 1)); fi; }
chk_not() { n=$((n + 1)); if printf '%s' "$out" | grep -qE -- "$2"; then echo "FAIL $1 (unexpected: $2)"; fail=$((fail + 1)); fi; }
export AP_QUEUE="$Q" AP_APPROVE_CMD=APPROVE_SH
out="$(python3 -I "$HERE/ap.py" --now "$NOW")"
chk "header counts: 3 pending, 5 entries, 1 expired" '^ap: 3 pending \(deduped from 5 queue entries\) · 1 expired'
chk "numbered 1..3" '^3\. '
chk_not "no 4th item" '^4\. '
chk "dedupe shows x2" 'x2'
chk "newest id of the dup group" 'APPROVE_SH aaaa00000002 "<your words>"'
chk_not "older dup id not offered" 'aaaa00000001 "'
chk "tmp paths in actions are fine" 'bbbb00000003'
chk "freshest first (1h-old refund group is item 1)" '^1\. \[refund / refund-script\]'
chk_not "expired hidden by default" 'cccc00000004'
chk "says it approves nothing" 'approves nothing'
out="$(python3 -I "$HERE/ap.py" --now "$NOW" --all)"
chk "--all lists the expired entry" 'EXPIRED'
chk "--all shows the expired id" 'cccc00000004'
# it must be read-only: queue file unchanged
n=$((n + 1)); before="$(cksum < "$Q")"; python3 -I "$HERE/ap.py" --now "$NOW" >/dev/null; [ "$before" = "$(cksum < "$Q")" ] || { echo "FAIL queue modified"; fail=$((fail + 1)); }
# missing queue file is not an error
out="$(AP_QUEUE="$T/none.md" python3 -I "$HERE/ap.py")"; chk "missing queue is fine" 'nothing pending'

if [ "$fail" -eq 0 ]; then echo "ap.test: PASS ($n checks)"; else echo "ap.test: FAIL ($fail of $n)"; exit 1; fi
