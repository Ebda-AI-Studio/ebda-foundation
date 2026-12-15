#!/usr/bin/env bash
# action-table hook, read-only work (Ahmad 2026-12-14): the 7 real false positives from the approvals queue must ALLOW, and every narrowing is paired with a DENY
# that proves it opened no hole. The existing deny suite is action-table.test.sh (unchanged); run both.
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

echo "--- read-only work is not denied (Ahmad 2026-12-14): 7 real false positives from the approvals queue must ALLOW, every real gate must still DENY"
SCR="$T/scratchpad"; mkdir -p "$SCR"
fx_rc() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":open(sys.argv[1]).read().replace("@SCR@", sys.argv[2])}}))' "$1" "$SCR" | bash "$HOOK" >/dev/null 2>&1; echo $?; }
for f in "$HERE"/fixtures/action-table-ro/case*.txt; do ok "false positive $(basename "$f" .txt): allow" "$(fx_rc "$f")" 0; done
for f in "$HERE"/fixtures/action-table-ro-deny/case*.txt; do ok "no hole opened $(basename "$f" .txt): DENY" "$(fx_rc "$f")" 2; done
ok "no DeprecationWarning on stderr (re.split maxsplit=)" "$(echo '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | bash "$HOOK" 2>&1 >/dev/null | grep -c Deprecat | tr -d ' ')" 0
echo "  -- narrowing edges: input redirects"
ok "python3 < file (code from a redirect) stays DENY"            "$(bash_rc 'python3 < evil.py')" 2
ok "bash -o pipefail < file stays DENY"                          "$(bash_rc 'bash -o pipefail < evil.sh')" 2
ok "bash script.sh < file (stdin is data): allow"                "$(bash_rc 'bash hook.sh < in.json')" 0
ok "cat < \$(stripe refunds create) still judges the substitution" "$(bash_rc 'cat < $(stripe refunds create)')" 2
ok "wc -l < file; cat file: allow"                               "$(bash_rc 'wc -l < list.txt; cat list.txt')" 0
echo "  -- narrowing edges: a file this command wrote"
ok "write then run a PYTHON file stays DENY"                     "$(bash_rc 'echo "print(1)" > r.py; python3 r.py')" 2
ok "write then python3 -m pytest <written> stays DENY"           "$(bash_rc 'echo "print(1)" > t_r.py; python3 -m pytest t_r.py')" 2
ok "write then awk -f <written> stays DENY"                      "$(bash_rc 'echo "BEGIN{}" > p.awk; awk -f p.awk d.txt')" 2
ok "write then bash <written> stays DENY"                        "$(bash_rc 'echo "ls" > r.sh; bash r.sh')" 2
ok "awk program over a file this command wrote: allow"           "$(bash_rc 'grep x a > b.txt; awk -F"|" "{print \$1}" b.txt')" 0
ok "python3 script.py <written data file>: allow"                "$(bash_rc 'cat a b > c.txt; python3 -I count.py c.txt')" 0
echo "  -- narrowing edges: backticks"
ok "perl -e with a backtick stripe refund stays DENY"            "$(bash_rc "perl -e 'print \`stripe refunds create --charge ch_1\`'")" 2
ok "bash -c with a single-quoted backtick refund stays DENY"     "$(bash_rc "bash -c 'echo \`stripe refunds create --charge ch_1\`'")" 2
ok "double-quoted backtick refund stays DENY"                    "$(bash_rc 'echo "`stripe refunds create --charge ch_1`"')" 2
ok "bare backtick refund next to a quoted one stays DENY"        "$(bash_rc "grep '\`x\`' f; \`stripe refunds create --charge ch_1\`")" 2
ok "ruby -e with a backtick stripe refund stays DENY"            "$(bash_rc "ruby -e 'puts \`stripe refunds create --charge ch_1\`'")" 2
echo "  -- narrowing edges: inline code text"
ok "inline code text that only NAMES a stripe command: allow"    "$(bash_rc "python3 -c 'print(\"docs: stripe refunds create\")'")" 0
ok "inline code that shells out gh pr merge --admin stays DENY"  "$(bash_rc "python3 -c 'import os; os.system(\"gh pr merge 1 --admin\")'")" 2
ok "inline node fetch to the Stripe API stays DENY"              "$(bash_rc "node -e 'fetch(\"https://api.stripe.com/v1/refunds\",{method:\"POST\"})'")" 2
ok "inline php file_get_contents to the Stripe API stays DENY"   "$(bash_rc "php -r 'file_get_contents(\"https://api.stripe.com/v1/payouts\");'")" 2
ok "inline awk piping to curl on a payment host stays DENY"      "$(bash_rc "awk 'BEGIN{\"curl -X POST https://api.stripe.com/v1/refunds\" | getline}'")" 2
echo "  -- narrowing edges: heredoc scripts run through a shell"
ok "heredoc shell script that runs a refund, run via a variable path: DENY"  "$(bash_rc "$(printf "S=/tmp/q\ncat > \$S/s.sh <<'EOF'\nstripe refunds create --charge ch_1\nEOF\nbash \$S/s.sh")")" 2
ok "heredoc shell script rewritten through another path spelling: DENY"      "$(bash_rc "$(printf "cat > /tmp/q/s.sh <<'EOF'\nls\nEOF\necho stripe refunds create > /tmp/q/../q/s.sh\nbash /tmp/q/s.sh")")" 2
ok "heredoc shell script (read-only gh) run twice: allow"                    "$(bash_rc "$(printf "cat > /tmp/q/s.sh <<'EOF'\ngh pr view 1\nEOF\nbash /tmp/q/s.sh; bash /tmp/q/s.sh")")" 0
echo "  -- narrowing edges: read-only tools and data-driven args"
ok "find -exec stripe stays DENY"                                "$(bash_rc 'find ~/Documents/mail -exec stripe refunds create --charge ch_1 \;')" 2
ok "du \$(cat list) over a mail dir: allow"                      "$(bash_rc 'du -sck ~/Documents/mail $(cat list.txt)')" 0
ok "awk system() of a stripe program stays DENY"                 "$(bash_rc "awk 'BEGIN{system(\"stripe refunds create --charge ch_1\")}'")" 2
ok "xargs gh pr merge (indirect) is DENY, the typed gh pr merge stays allowed" "$(bash_rc 'echo 1 | xargs gh pr merge')$(bash_rc 'gh pr merge 1 --squash')" 20
echo "  -- review round: the narrowings must not hide a real call"
ok "write an extensionless file then python3 -W ignore <it> stays DENY" "$(bash_rc 'echo "print(1)" > evil; python3 -W ignore evil')" 2
ok "write an extensionless file then bash -O extglob <it> stays DENY"   "$(bash_rc 'echo ls > evil; bash -O extglob evil')" 2
ok "perl -e system without parentheses stays DENY"                      "$(bash_rc "perl -e 'system \"stripe payouts create --amount 1\"'")" 2
ok "ruby -e exec without parentheses stays DENY"                        "$(bash_rc "ruby -e 'exec \"stripe payouts create --amount 1\"'")" 2
ok "python http.client POST to the Stripe API stays DENY"               "$(bash_rc "python3 -c 'from http import client as c; c.HTTPSConnection(\"api.stripe.com\").request(\"POST\",\"/v1/refunds\")'")" 2
ok "node import(https) POST to the Stripe API stays DENY"               "$(bash_rc "node -e 'import(\"https\").then(h=>h.request(\"https://api.stripe.com/v1/refunds\",{method:\"POST\"}))'")" 2
ok "inline text with the word system, a URL and Paymob (a register edit): allow" "$(bash_rc "python3 -c 'print(\"the system uses https://x.io and Paymob\")'")" 0
ok "heredoc shell script edited by sed -i before it runs stays DENY"    "$(bash_rc "$(printf "cat > /tmp/q/s.sh <<'EOF'\nls\nEOF\nsed -i '' 's/ls/stripe refunds create/' /tmp/q/s.sh\nbash /tmp/q/s.sh")")" 2
ok "heredoc python script overwritten by inline code before it runs stays DENY" "$(bash_rc "$(printf "cat > /tmp/q/s.py <<'EOF'\nprint(1)\nEOF\npython3 -c \"open('/tmp/q/s.py','w').write('x')\"\npython3 /tmp/q/s.py")")" 2
echo "  -- merge-indirect is NEW policy: the typed gh pr merge stays allowed, every indirect form is queued"
ok "bash -c wrapping a gh pr merge is DENY (a wrapper is indirect)"       "$(bash_rc 'bash -c "gh pr merge 12 --squash"')" 2
ok "inline code that can run a program and names gh pr merge is DENY (conservative)" "$(bash_rc "python3 -c 'import subprocess; print(\"gh pr merge notes\")'")" 2
ok "env-var command word: gh pr merge is DENY"                           "$(bash_rc 'G=gh; $G pr merge 5 --squash')" 2

echo "--- HOOK-NARROW-1215 (Ahmad): a command whose only effect is local is allowed whatever words it contains; anything that can reach a provider, production or a customer is judged as before"
LROOT="$T/lroot"; OUT="$T/outside"; mkdir -p "$LROOT" "$OUT"
printf '%s\n' 'import re, sys' 'print("refund report", len(sys.argv))' > "$LROOT/refund-report.py"
printf '%s\n' '#!/usr/bin/env bash' 'echo "refund suite ok"' 'grep -c refund /dev/null || true' > "$LROOT/refund-suite.test.sh"
printf '%s\n' 'import urllib.request' 'urllib.request.urlopen("https://api.stripe.com/v1/refunds")' > "$LROOT/pay.py"
printf '%s\n' '#!/usr/bin/env bash' 'curl -s -X POST https://api.ebda.app/admin/orders/$1/refund -d {}' > "$LROOT/pay.sh"
printf '%s\n' 'print("refund")' > "$OUT/refund-order.py"
printf '%s\n' '#!/usr/bin/env bash' 'echo ok' > "$LROOT/ok.sh"
printf '%s\n' 'import "./pay.mjs";' > "$LROOT/refund-side.mjs"
printf '%s\n' 'export * from"./pay.mjs";' > "$LROOT/refund-reexport.mjs"
lx_rc() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":open(sys.argv[1]).read().replace("@SCR@", sys.argv[2]).replace("@OUT@", sys.argv[3])}}))' "$1" "$LROOT" "$OUT" | (cd "$LROOT" && ACTION_TABLE_LOCAL_ROOTS="$LROOT" bash "$HOOK" >/dev/null 2>&1); echo $?; }
for f in "$HERE"/fixtures/action-table-local/case*.txt; do ok "local only $(basename "$f" .txt): allow" "$(lx_rc "$f")" 0; done
for f in "$HERE"/fixtures/action-table-local-python-old-rule/case*.txt; do ok "python is never local, the old rules decide $(basename "$f" .txt): DENY" "$(lx_rc "$f")" 2; done
for f in "$HERE"/fixtures/action-table-local-deny/case*.txt; do ok "can reach a provider $(basename "$f" .txt): DENY" "$(lx_rc "$f")" 2; done
echo "  -- the same local shapes are DENIED when the feature has no roots to trust (no local block in the config)"
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); c.pop("local",None); json.dump(c,open(sys.argv[2],"w"))' "$CFG" "$T/nolocal.json"
nl_rc() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":open(sys.argv[1]).read().replace("@SCR@", sys.argv[2])}}))' "$1" "$LROOT" | ACTION_TABLE_CONFIG="$T/nolocal.json" bash "$HOOK" >/dev/null 2>&1; echo $?; }
ok "without the local block the inline-python payment-word edit is DENIED again (the narrowing is the new block)" "$(nl_rc "$HERE/fixtures/action-table-local-python-old-rule/case1-inline-python-edit-with-payment-words.txt")" 2
echo "  -- hard lines unchanged"
ok "the approval store is still unreachable (plain path)"                 "$(bash_rc 'cat ~/.claude/action-table/approved.tsv')" 2
ok "approval store through a substitution naming action: DENY"            "$(bash_rc 'cat "$(echo ~/.claude/action-table/x)"')" 2
ok "local python that opens the approval store by name: DENY"             "$(bash_rc "python3 -c \"print(open('/Users/a/.claude/action-table/approved.tsv').read())\"")" 2
ok "gh pr merge --admin is still DENY"                                    "$(bash_rc 'gh pr merge 12 --admin --squash')" 2
ok "python os.system of a real stripe refund is DENY (a literal command is judged, not trusted)" "$(bash_rc "python3 -c \"import os; os.system('stripe refunds create --charge ch_1')\"")" 2

echo "---"; echo "action-table-read-only: $pass passed, $fail failed"; [ "$fail" = 0 ]
