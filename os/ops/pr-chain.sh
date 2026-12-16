#!/usr/bin/env bash
# pr-chain.sh <pr> [--reuse-review] : the controller's merge chain (FLOW-OPT-1 parts 3-4, HEAVY-ON-CI-1216).
#   CI first at head H -> red: STOP and list the red checks (no review spent)
#   -> green: independent review at H (or reuse an APPROVE already recorded for H)
#   -> stamp only if (review APPROVE at H) and (head is still H) -> merge gate -> wait for the merge.
# One chain per PR: refuses to start when another chain runs on the same PR.
# Wiring (env, all optional except REVIEW_CMD for a fresh review):
#   CHAIN_REPO     owner/name                         (default Ebda-AI-Studio/ebda-store)
#   CHAIN_DIR      working checkout of that repo     (default ~/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-store)
#   CHAIN_OUT      folder for review-<pr>.out files   (default ${TMPDIR:-/tmp}/pr-chain)
#   REVIEW_CMD     command run as: $REVIEW_CMD <pr>; must print "posted APPROVE" on approval
#   STAMP_CMD      command run as: $STAMP_CMD <pr> <sha>   (optional; the owner's standing stamp)
#   GATE_CMD       command run as: $GATE_CMD <pr> <sha> --repo <repo> (default ~/.claude/scripts/merge-gate.sh)
# A failing check whose name starts with "AI review" is not treated as red here (a size refusal clears after the
# controller review); the merge gate stays the judge of what must be green.
set -uo pipefail
n="${1:?usage: pr-chain.sh <pr> [--reuse-review]}"; MODE="${2:-}"
R="${CHAIN_REPO:-Ebda-AI-Studio/ebda-store}"
D="${CHAIN_DIR:-$HOME/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-store}"
O="${CHAIN_OUT:-${TMPDIR:-/tmp}/pr-chain}"; mkdir -p "$O"
GATE="${GATE_CMD:-$HOME/.claude/scripts/merge-gate.sh}"
cd "$D" || { echo "#$n STOP: no checkout at $D"; exit 2; }
LOCK="$O/chain-$n.lock"
if ! mkdir "$LOCK" 2>/dev/null; then echo "#$n STOP: another chain is running on this PR ($LOCK)"; exit 0; fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT
head_of() { gh pr view "$n" -R "$R" --json headRefOid --jq .headRefOid 2>/dev/null | tail -1; }
H="$(head_of)"; [ -n "$H" ] || { echo "#$n STOP: cannot read the PR head"; exit 2; }
echo "== #$n head $H (CI first, then review)"
timeout 4200 gh pr checks "$n" -R "$R" --watch > /dev/null 2>&1
red="$(gh pr checks "$n" -R "$R" 2>/dev/null | awk -F'\t' '$2=="fail" && $1 !~ /^AI review/ {print "  red: " $1}')"
[ -z "$red" ] || { echo "#$n STOP: checks not green at $H"; echo "$red"; exit 0; }
[ "$(head_of)" = "$H" ] || { echo "#$n STOP: head moved during CI; run the chain again"; exit 0; }
if [ "$MODE" = "--reuse-review" ] && grep -q "posted APPROVE" "$O/review-$n.out" 2>/dev/null && grep -q "$H" "$O/review-$n.head" 2>/dev/null; then
  echo "#$n reusing APPROVE review at $H"
else
  [ -n "${REVIEW_CMD:-}" ] || { echo "#$n STOP: REVIEW_CMD is not set"; exit 2; }
  printf '%s\n' "$H" > "$O/review-$n.head"
  timeout 1800 $REVIEW_CMD "$n" > "$O/review-$n.out" 2>&1
fi
tail -8 "$O/review-$n.out"
[ "$(head_of)" = "$H" ] || { echo "#$n STOP: head moved during review; run the chain again"; exit 0; }
grep -q "posted APPROVE" "$O/review-$n.out" || { echo "#$n STOP: review did not approve"; exit 0; }
[ -z "${STAMP_CMD:-}" ] || $STAMP_CMD "$n" "$H" 2>&1 | tail -3
timeout 2400 "$GATE" "$n" "$H" --repo "$R" 2>&1 | grep -v -E "^ |hint" | tail -3
s=""; for _ in $(seq 1 45); do s="$(gh pr view "$n" -R "$R" --json state --jq .state 2>/dev/null | tail -1)"; [ -n "$s" ] && [ "$s" != OPEN ] && break; sleep 60; done
echo "#$n final=$s"
