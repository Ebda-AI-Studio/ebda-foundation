#!/usr/bin/env bash
# pr-chain.sh <pr> [--reuse-review] : the controller's merge chain (FLOW-OPT-1 parts 3-4, HEAVY-ON-CI-1216).
#   CI first at head H -> anything not green: STOP and list it (no review spent)
#   -> green: independent review at H (or reuse an APPROVE already recorded for H)
#   -> stamp only if (review APPROVE at H) and (head is still H) -> merge gate -> wait for the merge.
# Fails CLOSED: zero checks, a gh error, a check still pending/cancelled/failed, or a moved head all stop the chain.
# One chain per PR: refuses to start when another chain runs on the same PR.
# Exit: 0 merged | 3 stopped (reason printed) | 1 gate refused / not merged in time | 2 usage or wiring error.
# Wiring (env):
#   CHAIN_REPO   owner/name (required)          CHAIN_DIR  working checkout of that repo (required)
#   CHAIN_OUT    folder for review files        (default ${TMPDIR:-/tmp}/pr-chain)
#   REVIEW_CMD   run as: $REVIEW_CMD <pr>; must print "posted APPROVE" on approval (required unless reusing)
#   STAMP_CMD    run as: $STAMP_CMD <pr> <sha>   (optional; the owner's standing stamp)
#   GATE_CMD     run as: $GATE_CMD <pr> <sha> --repo <repo> (default: merge-gate.sh next to this script)
# A check whose name starts with "AI review" is not a blocker here (a size refusal clears after the controller review);
# the merge gate stays the judge of what must be green.
set -uo pipefail
n="${1:-}"; MODE="${2:-}"
[ -n "$n" ] || { echo "usage: pr-chain.sh <pr> [--reuse-review]"; exit 2; }
R="${CHAIN_REPO:-}"; D="${CHAIN_DIR:-}"
[ -n "$R" ] && [ -n "$D" ] || { echo "#$n STOP: set CHAIN_REPO and CHAIN_DIR"; exit 2; }
O="${CHAIN_OUT:-${TMPDIR:-/tmp}/pr-chain}"; mkdir -p "$O"
GATE="${GATE_CMD:-$(cd "$(dirname "$0")" && pwd)/merge-gate.sh}"
cd "$D" || { echo "#$n STOP: no checkout at $D"; exit 2; }
LOCK="$O/chain-$n.lock"
if ! mkdir "$LOCK" 2>/dev/null; then echo "#$n STOP: another chain is running on this PR ($LOCK)"; exit 3; fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
head_of() { gh pr view "$n" -R "$R" --json headRefOid --jq .headRefOid 2>/dev/null | tail -1; }
H="$(head_of)"; [ -n "$H" ] || { echo "#$n STOP: cannot read the PR head"; exit 3; }
echo "== #$n head $H (CI first, then review)"
timeout 4200 gh pr checks "$n" -R "$R" --watch > /dev/null 2>&1
if ! rows="$(gh pr checks "$n" -R "$R" --json name,bucket --jq '.[] | [.name, .bucket] | @tsv' 2>/dev/null)"; then
  echo "#$n STOP: could not read the checks"; exit 3
fi
[ -n "$rows" ] || { echo "#$n STOP: no checks reported at $H (zero checks is never green)"; exit 3; }
notgreen="$(printf '%s\n' "$rows" | awk -F'\t' '$1 !~ /^AI review/ && $2 != "pass" && $2 != "skipping" {print "  " $2 ": " $1}')"
[ -z "$notgreen" ] || { echo "#$n STOP: checks not green at $H"; printf '%s\n' "$notgreen"; exit 3; }
[ "$(head_of)" = "$H" ] || { echo "#$n STOP: head moved during CI; run the chain again"; exit 3; }
if [ "$MODE" = "--reuse-review" ] && grep -q "posted APPROVE" "$O/review-$n.out" 2>/dev/null && grep -qx "$H" "$O/review-$n.head" 2>/dev/null; then
  echo "#$n reusing APPROVE review at $H"
else
  [ -n "${REVIEW_CMD:-}" ] || { echo "#$n STOP: REVIEW_CMD is not set"; exit 2; }
  printf '%s\n' "$H" > "$O/review-$n.head"
  timeout 1800 "$REVIEW_CMD" "$n" > "$O/review-$n.out" 2>&1
fi
tail -8 "$O/review-$n.out"
[ "$(head_of)" = "$H" ] || { echo "#$n STOP: head moved during review; run the chain again"; exit 3; }
grep -q "posted APPROVE" "$O/review-$n.out" || { echo "#$n STOP: review did not approve"; exit 3; }
[ -z "${STAMP_CMD:-}" ] || "$STAMP_CMD" "$n" "$H" 2>&1 | tail -3
if ! timeout 2400 "$GATE" "$n" "$H" --repo "$R" 2>&1 | grep -v -E "^ |hint" | tail -3; then :; fi
s=""; for _ in $(seq 1 45); do s="$(gh pr view "$n" -R "$R" --json state --jq .state 2>/dev/null | tail -1)"; [ -n "$s" ] && [ "$s" != OPEN ] && break; sleep "${CHAIN_POLL_SECONDS:-60}"; done
echo "#$n final=$s"
[ "$s" = MERGED ]
