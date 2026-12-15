#!/usr/bin/env bash
# drain_eligible.py --mode premerge: the last look at a PR right before a reviewed merge (lib/reviewed-merge.sh). One case per check, so removing any
# one condition turns its own line red. Anything that is not exactly the expected answer refuses.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
p=0; f=0
v() { printf '%s' "$1" | python3 -I "$HERE/drain_eligible.py" --mode premerge --sha abc123 --base main 2>/dev/null; }
chk() { # <what> <stdin> <expected prefix>
  local got; got="$(v "$2")"
  case "$got" in "$3"*) echo "PASS: $1"; p=$((p+1)) ;; *) echo "FAIL: $1 (got '$got', want '$3')"; f=$((f+1)) ;; esac
}
GOOD='{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[]}'
chk "a clean open PR on its reviewed head" "$GOOD" ok
chk "a draft" '{"state":"OPEN","isDraft":true,"baseRefName":"main","headRefOid":"abc123","labels":[]}' "refuse: the PR is a draft"
chk "another base" '{"state":"OPEN","isDraft":false,"baseRefName":"dev","headRefOid":"abc123","labels":[]}' "refuse: the PR no longer goes into main"
chk "a head that moved" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"def456","labels":[]}' "refuse: the head moved on"
chk "the label hold" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[{"name":"hold"}]}' "refuse: the PR is on hold"
chk "a closed PR" '{"state":"CLOSED","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[]}' "refuse: the PR is not open"
chk "a merged PR" '{"state":"MERGED","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[]}' "refuse: the PR is not open"
chk "risky-path without ai-review-passed" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[{"name":"risky-path"}]}' "refuse: a review label is missing"
chk "risky-path with ai-review-passed" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[{"name":"risky-path"},{"name":"ai-review-passed"}]}' ok
chk "risky without money-review-passed" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123","labels":[{"name":"risky"}]}' "refuse: a review label is missing"
chk "an empty answer" '' "refuse: the PR could not be read"
chk "an empty object" '{}' "refuse: the PR could not be read"
chk "an answer that is not JSON" 'not json' "refuse: the PR could not be read"
chk "a list instead of an object" '[]' "refuse: the PR could not be read"
chk "no labels field" '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"abc123"}' "refuse: the PR is not open or the answer is incomplete"
chk "isDraft missing" '{"state":"OPEN","baseRefName":"main","headRefOid":"abc123","labels":[]}' "refuse: the PR is not open or the answer is incomplete"
chk "isDraft not a boolean" '{"state":"OPEN","isDraft":"false","baseRefName":"main","headRefOid":"abc123","labels":[]}' "refuse: the PR is not open or the answer is incomplete"
chk "no base" '{"state":"OPEN","isDraft":false,"headRefOid":"abc123","labels":[]}' "refuse: the PR is not open or the answer is incomplete"
chk "no head" '{"state":"OPEN","isDraft":false,"baseRefName":"main","labels":[]}' "refuse: the PR is not open or the answer is incomplete"
echo "premerge-verdict: $p passed, $f failed"; [ "$f" -eq 0 ]
