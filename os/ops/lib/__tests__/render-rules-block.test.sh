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

# the macOS home prefix and the older company name are built at runtime: committed files hold neither literal
MACHOME="/""Users"
OLDCO="Force"" AI"
fixture() {  # $1 = extra line inside the every-repo bullet
  cat > "$T/CLAUDE.md" <<EOF
# rules
## 1. Identity
- Ebda AI Studio, Whisky 11, $OLDCO: companies (must never reach the hands)
## 2. Working style
- **Address him by name.** private, not every-repo
- **Merge flow, EVERY repo inside and outside Ebda (MERGE-BATCH-1221):**
  - batches of 3 to 5 for Ebda, $OLDCO and Whisky 11
  - never commit personal paths (\`$MACHOME/...\`); see [[feedback-x]] and (\`~/.claude/handoff/x.md\`)
$1
- **Policy (machine-readable):**
ask.money=ahmad
ask.other=default
review.trusted=someone-handle   # a person: must be dropped
- **Public repos, any owner:** pin ubuntu-24.04
## 3. THE CONSTITUTION
1. verify before asserting
## 4. Pointers
- detail lives elsewhere
EOF
}
export RULES_SOURCE_MIN=300 RRB_MIN=300   # the fixture is small; the real limits are proven in case 5
run()  { out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --hands 2>&1); rc=$?; }
hasnt() { if grep -qE "$1" <<<"$out"; then bad "$2" "$out"; else ok "$2"; fi; }
has()   { if grep -q "$1" <<<"$out"; then ok "$2"; else bad "$2" "$out"; fi; }

# 1. clean fixture -> exit 0, sanitized, small
fixture ""; run
[ "$rc" -eq 0 ] && ok "clean source renders" || bad "clean source renders (rc=$rc)" "$out"
n=$(printf '%s\n' "$out" | wc -c | tr -d ' ')
[ "$n" -le 4800 ] && ok "size $n <= 4800" || bad "size $n > 4800"
hasnt "$MACHOME/|~/|/home/" "no home paths"
hasnt "Ebda|Whisky|$OLDCO" "no company names"
hasnt 'trusted|someone-handle|\[\[' "no handles / wiki links"
has 'ask.money=ahmad' "policy block kept"
has 'pin ubuntu-24.04' "every-repo rules kept"
hasnt 'Address him|CONSTITUTION' "non-team sections excluded"

# 2. a personal path the sanitizer does not know -> guard refuses (exit 3)
# (a home path, not a literal macOS user path: the public-repo guard rejects those in committed files)
fixture "  - logs live in /home/someone/logs"; run
[ "$rc" -eq 3 ] && grep -q 'personal path or an email' <<<"$out" && ok "home path refused" || bad "home path refused (rc=$rc)" "$out"

# 3. an email -> refused
fixture "  - mail owner@example.com for approvals"; run
[ "$rc" -eq 3 ] && ok "email refused" || bad "email refused (rc=$rc)" "$out"

# 4. over 4.8 KB -> refused
fixture "$(python3 -c 'print("  - " + "x" * 5000)')"; run
[ "$rc" -eq 3 ] && grep -q '> 4800' <<<"$out" && ok "oversized block refused" || bad "oversized refused (rc=$rc)" "$out"

# 5. --write never replaces good rules with an empty or half block: exit 2, a reason, and the target byte for byte as it was
S="$T/SOUL.md"; good() { printf '%s\n' 'You are Ember.' '<!-- ONE-WAY:BEGIN old -->' 'the good old rules' '<!-- ONE-WAY:END -->' 'Be kind.' > "$S"; }
w() { out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --write "$S" 2>&1); rc=$?; }
kept() {  # <case> <words the reason must hold>
  { [ "$rc" -eq 2 ] && grep -q "$2" <<<"$out" && [ "$(cksum < "$S")" = "$before" ] && [ -z "$(find "$T" -name '.rules-*')" ]; } \
    && ok "$1: refused, target untouched" || bad "$1 (rc=$rc)" "$out"; }
good; before=$(cksum < "$S")
fixture ""; mkdir -p "$T/bin"; REALPY="$(command -v python3)"
printf '#!/bin/sh\n[ "$2" = - ] && exit 1\nexec "%s" "$@"\n' "$REALPY" > "$T/bin/python3"; chmod +x "$T/bin/python3"   # only the inline renderer fails
PATH="$T/bin:$PATH" w; kept "failed render" 'rendering failed'
: > "$T/CLAUDE.md"; w; kept "empty source" 'not complete'
fixture ""; sed '/^## 3\./,$d' "$T/CLAUDE.md" > "$T/cut"; cp "$T/cut" "$T/CLAUDE.md"; w; kept "source cut off before the constitution" 'sections'
fixture ""; printf '%s' "$(cat "$T/CLAUDE.md")" > "$T/cut"; cp "$T/cut" "$T/CLAUDE.md"; w; kept "source cut off in the middle of a line" 'no newline'
fixture ""; RULES_SOURCE_MIN="" ; unset RULES_SOURCE_MIN; w; kept "source under the real minimum size" 'at least 4000'; export RULES_SOURCE_MIN=300
RRB_MIN=99999 w; kept "block under the minimum size" 'at least 99999'
sed 's/^- \*\*\(Merge\|Public\)/- **x/; s/EVERY repo//; s/any owner//' "$T/CLAUDE.md" > "$T/cut"; cp "$T/cut" "$T/CLAUDE.md"; w; kept "no every-repo rule left" 'every-repo rules'
fixture ""; printf '%s\n' 'You are Ember.' '<!-- ONE-WAY:BEGIN old -->' 'rules' 'Persona text after a lost end marker.' > "$S"; before=$(cksum < "$S")
w; kept "target with a lost end marker" 'repair them by hand'
good; w
{ [ "$rc" -eq 0 ] && grep -q 'verify before asserting' "$S" && ! grep -q 'good old rules' "$S" && [ "$(sed -n 1p "$S")" = 'You are Ember.' ] && [ "$(tail -1 "$S")" = 'Be kind.' ]; } \
  && ok "a whole block is written, the text around it stays" || bad "good write (rc=$rc)" "$out"
# 6. the target is the source itself (link): refused before the backup, source byte for byte as it was
fixture ""; before=$(cksum < "$T/CLAUDE.md"); rm -f "$T"/SOUL.md*
for kind in symlink hardlink; do
  if [ $kind = symlink ]; then ln -s CLAUDE.md "$S"; else ln "$T/CLAUDE.md" "$S"; fi
  w; { [ "$rc" -eq 2 ] && grep -q 'is the source itself' <<<"$out" && [ "$(cksum < "$T/CLAUDE.md")" = "$before" ] && [ -z "$(find "$T" -name 'SOUL.md.bak*')" ]; } \
    && ok "target is a $kind to the source: refused, no backup, source untouched" || bad "$kind to the source (rc=$rc)" "$out"
  rm -f "$T"/SOUL.md*; fixture ""
done
# 7. --check on a target it cannot read is exit 2, not "differs" (1)
if [ "$(id -u)" != 0 ]; then
  good; chmod 000 "$S"; out=$(RRB_SRC="$T/CLAUDE.md" bash "$R" --check "$S" 2>&1); rc=$?; chmod 644 "$S"
  [ "$rc" -eq 2 ] && ok "--check on an unreadable target exits 2" || bad "unreadable target (rc=$rc)" "$out"
fi
: > "$T/CLAUDE.md"
for m in "" --body --hands; do
  so=$(RRB_SRC="$T/CLAUDE.md" bash "$R" ${m:+"$m"} 2>/dev/null); rc=$?
  { [ "$rc" -ne 0 ] && [ -z "$so" ]; } && ok "empty source: '${m:-print}' prints nothing and fails" || bad "'${m:-print}' on an empty source (rc=$rc)" "$so"
done

echo "# $pass passed, $failn failed"
[ "$failn" -eq 0 ]
