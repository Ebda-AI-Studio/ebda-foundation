#!/usr/bin/env bash
# Test for pr-stuck.sh with a stubbed gh (answers in the shape GraphQL returned on 2026-12-22). No network. Run: bash os/ops/tests/pr-stuck.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${PR_STUCK_SH:-$HERE/pr-stuck.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GH_BIN="$T/gh" CASE_DIR="$T" PR_STUCK_WAIT=0 PR_STUCK_NOW=2026-12-22T12:00:00Z
# call N answers from N.json; with no such file the call fails, like gh without a network
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
echo x >> "$CASE_DIR/calls"; i="$(grep -c x "$CASE_DIR/calls")"
[ -f "$CASE_DIR/$i.json" ] || exit 1
cat "$CASE_DIR/$i.json"
STUB
chmod +x "$T/gh"
fail=0; n=0
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
new() { rm -f "$T"/*.json "$T/calls"; }
# pr <number> <mergeable> <commit time> <workflow names, comma separated> [suite total] [PR opened at]
pr() {
  jq -nc --argjson n "$1" --arg m "$2" --arg at "$3" --arg w "$4" --arg tot "${5:-}" --arg opened "${6:-2026-12-22T08:00:00Z}" '
    ([$w | split(",")[] | select(. != "") | {workflowRun: {workflow: {name: .}}}] + [{workflowRun: null}]) as $s
    | {number: $n, mergeable: $m, createdAt: $opened, commits: {nodes: [{commit: {committedDate: $at,
        checkSuites: {totalCount: (if $tot == "" then ($s | length) else ($tot | tonumber) end), nodes: $s}}}]}}'
}
# answer <call number> [open PR total]: PRs on stdin
answer() { jq -sc --arg tot "${2:-}" '{data: {repository: {pullRequests: {totalCount: (if $tot == "" then length else ($tot | tonumber) end), nodes: .}}}}' > "$T/$1.json"; }
run() { rm -f "$T/calls"; out="$(bash "$SUT" "$@" 2>&1)"; rc=$?; }
has() { n=$((n + 1)); grep -qF -- "$1" <<< "$out" || bad "$2: missing '$1' in: $out"; }
hasnt() { n=$((n + 1)); if grep -qF -- "$1" <<< "$out"; then bad "$2: must not say '$1': $out"; fi; }
calls() { n=$((n + 1)); [ "$(grep -c x "$T/calls")" = "$1" ] || bad "$2: $(grep -c x "$T/calls") calls, want $1"; }
OLD=2026-12-22T11:00:00Z; FRESH=2026-12-22T11:55:00Z

new; { pr 1 MERGEABLE $OLD CI,CodeQL; pr 2 MERGEABLE $OLD CI; } | answer 1; run o/ebda-store
has "conflicts with main (GitHub starts no CI): store none" "all fine"; has "no CI run after 10 min: store none" "all fine"
hasnt "not known" "all fine"; calls 1 "no UNKNOWN, no second question"

new; { pr 1622 CONFLICTING $OLD CI; pr 1647 CONFLICTING $OLD CodeQL; pr 3 MERGEABLE $OLD CI; } | answer 1; run o/ebda-store
has "starts no CI): store #1622 #1647" "conflicts are listed"
has "no CI run after 10 min: store #1647" "CodeQL alone is not a CI run"

# ebda-whatsapp names the same workflow "ci" (its real list on 2026-12-22)
new; { pr 258 MERGEABLE $OLD "CodeQL,AI review,capability ratchet,ci,Deploy change label,gitleaks"; pr 300 MERGEABLE $OLD "CodeQL,AI review,capability ratchet,gitleaks"; } | answer 1
run o/ebda-whatsapp; has "after 10 min: whatsapp #300" "a workflow named ci is a CI run"; hasnt "#258" "a workflow named ci is a CI run"

# the real CI workflow is named exactly CI
new; pr 5 MERGEABLE $OLD "CI full tier (pre-merge),PR quality" | answer 1; run o/ebda-store
has "after 10 min: store #5" "another workflow whose name starts with CI does not count"
new; pr 5 MERGEABLE $OLD "" | answer 1; run o/ebda-store; has "after 10 min: store #5" "no workflow at all"
new; pr 5 MERGEABLE $FRESH "" | answer 1; run o/ebda-store; has "after 10 min: store none" "a 5 minute old head still has time"
new; pr 5 MERGEABLE $OLD "" "" $FRESH | answer 1; run o/ebda-store; has "after 10 min: store none" "an old commit in a PR opened 5 minutes ago still has time"
new; pr 5 MERGEABLE $OLD "PR quality" 80 | answer 1; run o/ebda-store
has "after 10 min: store none, not known #5" "a cut list of suites is not known"

# UNKNOWN is asked once more
new; { pr 7 UNKNOWN $OLD CI; pr 8 UNKNOWN $OLD CI; pr 9 UNKNOWN $OLD CI; } | answer 1
{ pr 7 CONFLICTING $OLD CI; pr 8 UNKNOWN $OLD CI; pr 9 MERGEABLE $OLD CI; } | answer 2; run o/ebda-store
has "starts no CI): store #7, not known #8" "the second answer counts, the rest is not known"; calls 2 "UNKNOWN asks once more, and only once"
hasnt "#9" "a PR that turned out fine is not listed"
new; pr 7 UNKNOWN $OLD CI | answer 1; run o/ebda-store
has "starts no CI): store none, not known #7" "the second call fails: still not known"
new; pr 7 SOMETHING_NEW $OLD CI | answer 1; run o/ebda-store; has "not known #7" "an unexpected word is not known"

# answers that prove nothing are never "none"
new; run o/ebda-store
has "starts no CI): store not known (GitHub gave no usable answer)" "the call fails"; has "after 10 min: store not known" "the call fails"; hasnt "none" "the call fails"
new; echo '{"errors":[{"message":"rate limited"}],"data":{"repository":null}}' > "$T/1.json"; run o/ebda-store
has "starts no CI): store not known" "an error body"; hasnt "none" "an error body"
new; pr 1 MERGEABLE $OLD CI | answer 1 140; run o/ebda-store; has "not known: 139 more PRs" "more PRs than one answer holds"

# two repos, one call each
new; pr 1 CONFLICTING $OLD CI | answer 1; pr 2 MERGEABLE $OLD CodeQL | answer 2; run o/ebda-store o/ebda-foundation
has "starts no CI): store #1 · foundation none" "two repos"; has "after 10 min: store none · foundation #2" "two repos"; calls 2 "one call per repo"
new; run; n=$((n + 1)); [ "$rc" -eq 2 ] || bad "no repo is a usage error (rc=$rc)"
if [ "$fail" -eq 0 ]; then echo "pr-stuck.test: PASS ($n checks)"; else echo "pr-stuck.test: FAIL ($fail of $n)"; exit 1; fi
