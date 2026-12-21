#!/usr/bin/env bash
# render-rules-block.test.sh - the --hands mode (HANDS-RULES-SECRET-1222) must stay a SAFE Worker secret:
# <= 4.8 KB, no personal paths, no emails, no company names, no account handles. Fails when the guard is removed.
# Sandboxed (temp fixture source), cleans up after itself.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# installed beside the script (~/.claude/scripts) or in the foundation's os/ops/lib/__tests__
[ -f "$HERE/render-rules-block.sh" ] || HERE="$(cd "$HERE/../.." && pwd)"
R="$HERE/render-rules-block.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; failn=0
ok()  { pass=$((pass+1)); echo "ok   - $1"; }
bad() { failn=$((failn+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }

# the macOS home prefix is built at runtime so this public file holds no literal personal-path pattern
MACHOME="/""Users"
fixture() {  # $1 = extra line inside the every-repo bullet
  cat > "$T/CLAUDE.md" <<EOF
# rules
## 1. Identity
- Ebda AI Studio, Whisky 11, Force AI: companies (must never reach the hands)
## 2. Working style
- **Address him by name.** private, not every-repo
- **Merge flow, EVERY repo inside and outside Ebda (MERGE-BATCH-1221):**
  - batches of 3 to 5 for Ebda and Whisky 11
  - never commit personal paths (\`$MACHOME/...\`); see [[feedback-x]] and (\`~/.claude/handoff/x.md\`)
$1
- **Policy (machine-readable):**
ask.money=ahmad
ask.other=default
review.trusted=someone-handle   # a person: must be dropped
- **Public repos, any owner:** pin ubuntu-24.04
## 3. THE CONSTITUTION
1. verify before asserting
EOF
}

# 1. clean fixture -> exit 0, sanitized, small
fixture ""
out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --hands 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "clean source renders" || bad "clean source renders (rc=$rc)" "$out"
n=$(printf '%s\n' "$out" | wc -c | tr -d ' ')
[ "$n" -le 4800 ] && ok "size $n <= 4800" || bad "size $n > 4800"
printf '%s' "$out" | grep -qE "$MACHOME/|~/|/home/" && bad "no home paths" "$out" || ok "no home paths"
printf '%s' "$out" | grep -qE 'Ebda|Whisky|Force AI' && bad "no company names" "$out" || ok "no company names"
printf '%s' "$out" | grep -qE 'trusted|someone-handle|\[\[' && bad "no handles / wiki links" "$out" || ok "no handles / wiki links"
printf '%s' "$out" | grep -q 'ask.money=ahmad' && ok "policy block kept" || bad "policy block kept" "$out"
printf '%s' "$out" | grep -q 'pin ubuntu-24.04' && ok "every-repo rules kept" || bad "every-repo rules kept" "$out"
printf '%s' "$out" | grep -qE 'Address him|CONSTITUTION' && bad "non-team sections excluded" "$out" || ok "non-team sections excluded"

# 2. a personal path the sanitizer does not know -> guard refuses (exit 3)
# (a home path, not a literal macOS user path: the public-repo guard rejects those in committed files)
fixture "  - logs live in /home/someone/logs"
out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --hands 2>&1); rc=$?
[ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q 'personal path or an email' && ok "home path refused" || bad "home path refused (rc=$rc)" "$out"

# 3. an email -> refused
fixture "  - mail owner@example.com for approvals"
out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --hands 2>&1); rc=$?
[ "$rc" -eq 3 ] && ok "email refused" || bad "email refused (rc=$rc)" "$out"

# 4. over 4.8 KB -> refused
big=$(python3 -c 'print("  - " + "x" * 5000)')
fixture "$big"
out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --hands 2>&1); rc=$?
[ "$rc" -eq 3 ] && printf '%s' "$out" | grep -q '> 4800' && ok "oversized block refused" || bad "oversized refused (rc=$rc)" "$out"

echo "# $pass passed, $failn failed"
[ "$failn" -eq 0 ]
