#!/usr/bin/env bash
# action-table hook (canon D02-015): queued classes are denied and parked in the approvals-queue file; auto carve-outs and unmatched calls pass;
# an approved entry (status + quote) lets the same action through; a missing config is loud; secrets never reach the queue.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OPS="$HERE/.."
HOOK="$OPS/hooks/action-table.sh"
CFG="$OPS/../config/action-table.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export ACTION_TABLE_CONFIG="$CFG" ACTION_TABLE_QUEUE="$T/queue.md" CLAUDE_SESSION_ID=test-session
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
bash_rc() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" | bash "$HOOK" >/dev/null 2>&1; echo $?; }
mcp_rc()  { python3 -c 'import json,sys; print(json.dumps({"tool_name":sys.argv[1],"tool_input":json.loads(sys.argv[2])}))' "$1" "${2:-{\}}" | bash "$HOOK" >/dev/null 2>&1; echo $?; }

echo "--- queued: money out"
ok "stripe payout create: DENY"            "$(bash_rc 'stripe payouts create --amount 1000 --currency egp')" 2
ok "stripe transfers create: DENY"         "$(bash_rc 'stripe transfers create --amount=5 --destination acct_1')" 2
ok "curl POST to paymob: DENY"             "$(bash_rc 'curl -X POST https://accept.paymob.com/api/acceptance/void_refund/refund -d {}')" 2
ok "curl with -d to kashier: DENY"         "$(bash_rc 'curl -s https://api.kashier.io/payouts -d amount=1')" 2
ok "wrangler d1 remote money UPDATE: DENY" "$(bash_rc 'npx wrangler d1 execute ebda-platform --remote --command "UPDATE wallet SET balance=0"')" 2
ok "MCP stripe create_payout: DENY"        "$(mcp_rc mcp__plugin_small-business_stripe__create_payout '{"amount":1}')" 2
echo "--- queued: refunds, disputes"
ok "stripe refunds create: DENY"           "$(bash_rc 'stripe refunds create --charge ch_1')" 2
ok "node refund script: DENY"              "$(bash_rc 'node scripts/refund-order.mjs ORD-1')" 2
ok "bash -c wrapped refund: DENY"          "$(bash_rc 'bash -c "stripe refunds create --charge ch_1"')" 2
ok "chained after ls: DENY"                "$(bash_rc 'ls && stripe disputes close dp_1')" 2
ok "env-prefixed dispute script: DENY"     "$(bash_rc 'FOO=1 npx tsx scripts/dispute-respond.ts')" 2
ok "MCP refund tool: DENY"                 "$(mcp_rc mcp__plugin_x__issue_refund '{"id":1}')" 2
echo "--- queued: legal promises, irreversible sends"
ok "MCP docusign create_envelope: DENY"    "$(mcp_rc mcp__plugin_small-business_docusign__create_envelope '{}')" 2
ok "curl POST WhatsApp graph messages: DENY" "$(bash_rc 'curl -X POST https://graph.facebook.com/v21.0/123/messages -d {}')" 2
ok "send-template script: DENY"            "$(bash_rc 'node scripts/send-template.mjs --to 2010')" 2
ok "sendmail: DENY"                        "$(bash_rc 'sendmail ahmad@example.com')" 2
ok "MCP gmail send_message: DENY"          "$(mcp_rc mcp__plugin_small-business_gmail__send_message '{"to":"a@b.c"}')" 2
ok "MCP gmail reply: DENY"                 "$(mcp_rc mcp__plugin_small-business_gmail__reply '{}')" 2
echo "--- allowed: auto carve-outs and unmatched"
ok "gh pr merge: allow"                    "$(bash_rc 'gh pr merge 12 --squash --delete-branch')" 0
ok "merge-gate.sh: allow"                  "$(bash_rc 'bash ops/merge-gate.sh 12')" 0
ok "notify Ahmad: allow"                   "$(bash_rc 'brain-send "refund queued"')" 0
ok "vitest on a refund test: allow"        "$(bash_rc 'npx vitest run refund-excess')" 0
ok "npm test: allow"                       "$(bash_rc 'npm test')" 0
ok "GET to paymob: allow"                  "$(bash_rc 'curl -s https://accept.paymob.com/api/ecommerce/orders')" 0
ok "stripe refunds list (read): allow"     "$(bash_rc 'stripe refunds list --limit 3')" 0
ok "wrangler d1 remote SELECT: allow"      "$(bash_rc 'npx wrangler d1 execute ebda-platform --remote --command "SELECT count(*) FROM orders"')" 0
ok "git commit mentioning refund: allow"   "$(bash_rc 'git commit -m "fix refund bound; stripe refunds create docs"')" 0
ok "grep refund: allow"                    "$(bash_rc 'grep -rn refund src')" 0
ok "echoing a stripe command: allow"       "$(bash_rc 'echo stripe payouts create')" 0
ok "MCP gmail create_draft: allow"         "$(mcp_rc mcp__plugin_small-business_gmail__create_draft '{}')" 0
ok "MCP stripe list_refunds (read): allow" "$(mcp_rc mcp__plugin_small-business_stripe__list_refunds '{}')" 0
ok "non-Bash/MCP tool: allow"              "$(echo '{"tool_name":"Write","tool_input":{"command":"stripe refunds create"}}' | bash "$HOOK" >/dev/null 2>&1; echo $?)" 0
ok "garbage stdin: allow"                  "$(echo 'not json' | bash "$HOOK" >/dev/null 2>&1; echo $?)" 0

echo "--- queue file content"
Q="$T/queue.md"
ok "queue file written"                    "$([ -s "$Q" ] && echo yes || echo no)" yes
ok "entry has decision"                    "$(grep -c '^- decision:' "$Q" | tr -d ' ' | awk '{print ($1>0)?"yes":"no"}')" yes
ok "entry has default taken"               "$(grep -c '^- default taken:' "$Q" | tr -d ' ' | awk '{print ($1>0)?"yes":"no"}')" yes
ok "entry has cost if wrong"               "$(grep -c '^- cost if wrong:' "$Q" | tr -d ' ' | awk '{print ($1>0)?"yes":"no"}')" yes
ok "session recorded"                      "$(grep -c '^- session: test-session' "$Q" | tr -d ' ' | awk '{print ($1>0)?"yes":"no"}')" yes
before="$(grep -c '^<!-- id:' "$Q")"; bash_rc 'stripe refunds create --charge ch_1' >/dev/null
ok "same action again does not duplicate"  "$(grep -c '^<!-- id:' "$Q")" "$before"

echo "--- secrets never reach the queue"
SQ="$T/secret-queue.md"
FAKEKEY="sk_""live_ABCDEFGH12345678"   # built at runtime so no key-shaped literal sits in the repo (gitleaks)
printf '{"tool_name":"Bash","tool_input":{"command":"curl -X POST https://accept.paymob.com/api/x -H \\"Authorization: Bearer abcDEF123456SECRETVALUE\\" -d %s"}}' "$FAKEKEY" | ACTION_TABLE_QUEUE="$SQ" bash "$HOOK" >/dev/null 2>&1
ok "denied"                                "$([ -s "$SQ" ] && echo yes || echo no)" yes
ok "no secret value in the entry"          "$(grep -c 'SECRETVALUE\|ABCDEFGH12345678' "$SQ" | tr -d ' ')" 0

echo "--- approval (status + quote) lets the exact action through"
AQ="$T/approve-queue.md"
cmd='stripe refunds create --charge ch_APPROVE'
ok "first: DENY and queued"                "$(printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd" | ACTION_TABLE_QUEUE="$AQ" bash "$HOOK" >/dev/null 2>&1; echo $?)" 2
sed -i.bak 's/^- status: queued/- status: approved/' "$AQ"
ok "status approved but no quote: still DENY" "$(printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd" | ACTION_TABLE_QUEUE="$AQ" bash "$HOOK" >/dev/null 2>&1; echo $?)" 2
printf -- '- quote: "refund ch_APPROVE, go" (Ahmad via main session)\n' >> "$AQ"
ok "approved with quote: allow"            "$(printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$cmd" | ACTION_TABLE_QUEUE="$AQ" bash "$HOOK" >/dev/null 2>&1; echo $?)" 0
ok "a different refund is still DENY"      "$(printf '{"tool_name":"Bash","tool_input":{"command":"stripe refunds create --charge ch_OTHER"}}' | ACTION_TABLE_QUEUE="$AQ" bash "$HOOK" >/dev/null 2>&1; echo $?)" 2

echo "--- a dead gate is loud"
out="$(echo '{"tool_name":"Bash","tool_input":{"command":"stripe refunds create"}}' | ACTION_TABLE_CONFIG="$T/none.json" AT_HERE=/nonexistent bash -c 'cd /; HOME=/nonexistent bash "'"$HOOK"'"' 2>&1)"
ok "missing config says gate NOT active"   "$(printf '%s' "$out" | grep -c 'gate NOT active' | tr -d ' ')" 1
echo "---"; echo "action-table: $pass passed, $fail failed"; [ "$fail" = 0 ]
