#!/usr/bin/env bash
# lib/reviewed-merge.sh, the last check before a reviewed merge, run on its own with a stubbed gh and a stubbed gate. One case per check: removing any one
# check turns its own line red. The script never merges itself: on success it runs the repo's gate once more with MERGE_GATE_MERGE_CMD unset.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
RM="$HERE/reviewed-merge.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
mkdir -p "$T/bin" "$T/sd" "$T/co" "$T/home"
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
case "$1 $2" in
  # a failing call may still have printed a good-looking answer (a killed gh): the exit status alone must refuse
  "pr view") cat "$T/pr.json"; [ -f "$T/pr-fail" ] && exit 1; exit 0 ;;
  "api repos"*) cat "$T/statuses.json"; [ -f "$T/st-fail" ] && exit 1; exit 0 ;;
  *) exit 1 ;;
esac
STUB
cat > "$T/gate.sh" <<'STUB'
#!/bin/bash
printf 'args=%s|mgmc=%s|active=%s|cwd=%s\n' "$*" "${MERGE_GATE_MERGE_CMD-unset}" "${REVIEWED_MERGE_ACTIVE:-}" "$PWD" >> "$T/handover.log"
exit "$(cat "$T/gate.rc" 2>/dev/null || echo 0)"
STUB
chmod +x "$T/bin/gh" "$T/gate.sh"
export T PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
GOODPR='{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"a1","labels":[]}'
good() { # a clean world: enabled, no stop files, an open PR, a valid review
  rm -f "$T/sd/r.stop" "$T/home/drain.stop" "$T/pr-fail" "$T/st-fail" "$T/gate.rc" "$T/handover.log"; touch "$T/sd/r.enabled"
  printf '%s' "$GOODPR" > "$T/pr.json"
  echo '[{"context":"controller/review","state":"success","created_at":"2026-12-08T10:00:00Z","creator":{"login":"boss"},"description":"session=abc reviewed"}]' > "$T/statuses.json"
}
# rm_run <shell text>: runs the script as the drain would (the text may change the environment first)
rm_run() { ( export DRAIN_NAME=r DRAIN_STATE_DIR="$T/sd" DRAIN_GLOBAL_STOP="$T/home/drain.stop"; eval "$1"; bash "$RM" o/r 1 a1 boss "${CO:-$T/co}" "${GATE:-$T/gate.sh}" ) >"$T/out" 2>&1; }
refused() { # <what> <text the message names>: exit 1 and the gate never ran
  local rc=$?; [ "$rc" = 1 ] && grep -q "REFUSED PR 1: .*$2" "$T/out" && [ ! -s "$T/handover.log" ] && ok "refuses: $1" || no "did not refuse: $1 (rc $rc, $(cat "$T/out") / $(cat "$T/handover.log" 2>/dev/null))"; }

good; rm_run 'export MERGE_GATE_MERGE_CMD=false'; rc=$?
{ [ "$rc" = 0 ] && [ "$(wc -l < "$T/handover.log" | tr -d ' ')" = 1 ] && grep -q "^args=1 a1 --repo o/r --polls 1 --interval 0 --max-wait-min 0|mgmc=unset|active=1|cwd=.*co$" "$T/handover.log"; } && ok "all clear: the repo's gate runs once more, one poll, from the checkout, MERGE_GATE_MERGE_CMD removed, hand-over marked" || no "hand-over ($(cat "$T/handover.log" 2>&1) / $(cat "$T/out"))"
good; echo 2 > "$T/gate.rc"; rm_run :; rc=$?; [ "$rc" = 2 ] && ok "the gate's own answer is the answer (exit 2 stays 2)" || no "gate rc lost ($rc)"
good; touch "$T/sd/r.stop"; rm_run :; refused "the stop file of the loop" "stop file"
good; touch "$T/home/drain.stop"; rm_run :; refused "the global stop file" "global stop file"
good; rm -f "$T/sd/r.enabled"; rm_run :; refused "the switch is off (no enabled file)" "switched off"
good; rm_run 'unset DRAIN_GLOBAL_STOP'; refused "the global stop file is not known" "not known"
good; rm_run 'unset DRAIN_NAME'; refused "the loop's name is not known" "not known"
good; rm_run 'unset DRAIN_STATE_DIR'; refused "the state dir is not known" "not known"
good; rm_run 'export REVIEWED_MERGE_ACTIVE=1'; refused "called from inside its own hand-over" "its own hand-over"
good; touch "$T/pr-fail"; rm_run :; refused "the PR cannot be read" "could not be read"
good; echo '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"a1","labels":[{"name":"hold"}]}' > "$T/pr.json"; rm_run :; refused "label hold" "on hold"
good; echo '{"state":"OPEN","isDraft":true,"baseRefName":"main","headRefOid":"a1","labels":[]}' > "$T/pr.json"; rm_run :; refused "a draft" "a draft"
good; echo '{"state":"OPEN","isDraft":false,"baseRefName":"dev","headRefOid":"a1","labels":[]}' > "$T/pr.json"; rm_run :; refused "another base" "no longer goes into main"
good; echo '{"state":"OPEN","isDraft":false,"baseRefName":"main","headRefOid":"zz","labels":[]}' > "$T/pr.json"; rm_run :; refused "the head moved" "head moved"
good; echo '{}' > "$T/pr.json"; rm_run :; refused "an empty PR answer" "could not be read"
good; rm_run 'export DRAIN_BASE=dev'; refused "the expected base is another one" "no longer goes into dev"
good; touch "$T/st-fail"; rm_run :; refused "the review cannot be read" "could not be read"
good; echo '[{"context":"controller/review","state":"failure","created_at":"2026-12-08T10:00:00Z","creator":{"login":"boss"},"description":"session=abc"}]' > "$T/statuses.json"; rm_run :; refused "a review that says no" "no valid review"
good; echo '[]' > "$T/statuses.json"; rm_run :; refused "no review at all" "no valid review"
good; echo '[{"context":"controller/review","state":"success","created_at":"2026-12-08T10:00:00Z","creator":{"login":"someone-else"},"description":"session=abc"}]' > "$T/statuses.json"; rm_run :; refused "a review by an account that is not allowed" "no valid review"
good; echo 'not json' > "$T/statuses.json"; rm_run :; refused "an unreadable review answer" "no valid review"
good; GATE="$T/missing.sh" rm_run :; refused "the repo's gate is missing" "gate .* is missing"
good; CO="$T/nowhere" rm_run :; refused "the checkout is gone" "checkout .* is gone"
echo "reviewed-merge: $p passed, $f failed"; [ "$f" -eq 0 ]
