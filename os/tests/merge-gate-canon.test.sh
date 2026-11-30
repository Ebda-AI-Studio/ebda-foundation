#!/usr/bin/env bash
# Canon guards inside merge-gate.sh itself (M02 red main; D05-002 review separation is added to the same block).
# Runs BOTH copies (ops/merge-gate.sh = the vendored source, os/ops/merge-gate.sh = the OS install) against faked gh output, --dry-run, no network.
# Usage: bash os/tests/merge-gate-canon.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.claude/handoff"
SHA=aaaaaaa1bbbbbbb2
cat > "$T/view.json" <<J
{"state":"OPEN","headRefOid":"$SHA","mergeable":"MERGEABLE","statusCheckRollup":[{"__typename":"CheckRun","name":"Gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T08:00:00Z","completedAt":"2026-11-30T08:01:00Z"}]}
J
run_label() { # run_label <script> <labels-file> <main-runs-json|-> [extra env...]
  local script="$1" labels="$2" runs="$3"; shift 3
  env "$@" MERGE_GATE_VIEW_CMD="cat $T/view.json" MERGE_GATE_REQUIRED_JSON='["Gate"]' MERGE_GATE_LABELS_CMD="cat $labels" \
    ${runs:+MERGE_GATE_MAIN_RUNS_CMD="$runs"} MERGE_GATE_MAX_TICKS=2 \
    bash "$script" 7 "$SHA" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 --dry-run 2>&1
}
: > "$T/labels-none"; echo fixes-main > "$T/labels-fix"; printf 'feature\nfixes-main\n' > "$T/labels-fix2"
echo '[{"workflowName":"CI","conclusion":"failure","headSha":"deadbeefcafe","createdAt":"2026-11-30T07:00:00Z"},{"workflowName":"CI","conclusion":"success","headSha":"0ldgreen0000","createdAt":"2026-11-29T07:00:00Z"}]' > "$T/main-red.json"
echo '[{"workflowName":"CI","conclusion":"success","headSha":"greengreen00","createdAt":"2026-11-30T07:00:00Z"},{"workflowName":"CI","conclusion":"failure","headSha":"0ldred000000","createdAt":"2026-11-29T07:00:00Z"}]' > "$T/main-green.json"
echo '[{"workflowName":"Nightly","conclusion":"failure","headSha":"nightly00000","createdAt":"2026-11-30T07:00:00Z"}]' > "$T/main-other.json"
echo '[{"workflowName":"CI","conclusion":"cancelled","headSha":"cancelled0000","createdAt":"2026-11-30T09:00:00Z"},{"workflowName":"CI","conclusion":"success","headSha":"greengreen00","createdAt":"2026-11-30T07:00:00Z"}]' > "$T/main-cancel.json"

for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "main is red" <<<"$out" && grep -q "fixes-main" <<<"$out" && ok "$n: red main refuses a normal PR (exit 1)" || no "$n: red main did not refuse (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-fix" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 0 ] && grep -q "DRY RUN, would merge" <<<"$out" && ok "$n: fixes-main PR passes on red main" || no "$n: fixes-main refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-fix2" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: fixes-main among several labels passes" || no "$n: multi-label fixes-main refused (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: green main (older red run ignored) merges" || no "$n: green main refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-cancel.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a newer CANCELLED run is not red" || no "$n: cancelled run read as red (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-other.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: another workflow's failure is not main-red (only the CI workflow counts)" || no "$n: foreign workflow blocked (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "false")"; rc=$?
  [ "$rc" = 2 ] && grep -q "fails closed" <<<"$out" && ok "$n: unreadable main runs wait, then give up (exit 2, nothing merged)" || no "$n: unreadable main did not fail closed (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-red.json" MERGE_GATE_MAIN_WORKFLOW=none)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: MERGE_GATE_MAIN_WORKFLOW=none disables the check" || no "$n: none did not disable (rc=$rc)"
done
# ---- D05-002 reviewer session separation + needs-ahmad on money/auth/migration paths
printf 'src/ui/Button.tsx\ndocs/readme.md\n' > "$T/files-ui"
printf 'src/ui/Button.tsx\nsrc/payments/refund.ts\n' > "$T/files-money"
printf 'apps/api/auth/session.ts\n' > "$T/files-auth"
printf 'migrations/0042_add_col.sql\n' > "$T/files-mig"
printf 'src/design/tokens.ts\nsrc/auth-ui-copy.md\n' > "$T/files-benign"
echo needs-ahmad > "$T/labels-na"; printf 'fixes-main\nhotfix\n' > "$T/labels-bypass"
printf 'feat: x\n\nCo-Authored-By: C <a@b>\nClaude-Session: https://claude.ai/code/session_AUTHOR1\n' > "$T/msg-author"
printf 'feat: x\n\nno trailer here\n' > "$T/msg-none"
sg() { # sg <script> <labels> <files> <author-msg> <review-description|->
  run_label "$1" "$2" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $3" MERGE_GATE_AUTHOR_SESSION_CMD="cat $4" MERGE_GATE_REVIEW_SESSION_CMD="echo '$5'"
}
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" 'session=session_AUTHOR1 verdict=pass')"; rc=$?
  [ "$rc" = 1 ] && grep -q "is the author session" <<<"$out" && ok "$n: reviewer session == Claude-Session trailer: refused (exit 1)" || no "$n: self-review not refused (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" 'session=session_OTHER2 verdict=pass')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a different reviewer session passes" || no "$n: independent review refused (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-none" 'session=session_AUTHOR1')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: no trailer on the head commit: no session to compare, passes" || no "$n: missing trailer refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: no review artifact: this check passes (other gates demand a review)" || no "$n: missing artifact refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-none" "$T/files-money" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && grep -q "needs-ahmad" <<<"$out" && ok "$n: money path without needs-ahmad refused" || no "$n: money path not refused (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-auth" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: auth path without needs-ahmad refused" || no "$n: auth path not refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: migration path without needs-ahmad refused" || no "$n: migration path not refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: money path WITH needs-ahmad passes" || no "$n: needs-ahmad did not pass (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-bypass" "$T/files-money" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: fixes-main/hotfix do NOT waive needs-ahmad" || no "$n: bypass label waived needs-ahmad (rc=$rc)"
  out="$(sg "$script" "$T/labels-none" "$T/files-benign" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: design tokens / auth-ui-copy are not sensitive paths" || no "$n: benign paths flagged (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=session_AUTHOR1')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: needs-ahmad does not waive the author==reviewer refusal" || no "$n: self-review passed with needs-ahmad (rc=$rc)"
  # fail closed: a failing gh (stubbed as `false`) must never read as "no session" = pass
  out="$(run_label "$script" "$T/labels-none" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-ui" MERGE_GATE_AUTHOR_SESSION_CMD="false" MERGE_GATE_REVIEW_SESSION_CMD="echo 'session=x'")"; rc=$?
  [ "$rc" = 2 ] && grep -q "author session check fails closed" <<<"$out" && ok "$n: failing gh on the head commit read fails closed (exit 2)" || no "$n: failing author lookup did not fail closed (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-ui" MERGE_GATE_AUTHOR_SESSION_CMD="cat $T/msg-author" MERGE_GATE_REVIEW_SESSION_CMD="false")"; rc=$?
  [ "$rc" = 2 ] && grep -q "reviewer separation check fails closed" <<<"$out" && ok "$n: failing gh on the review artifact read fails closed (exit 2)" || no "$n: failing reviewer lookup did not fail closed (rc=$rc): $out"
done
echo "merge-gate-canon: $p passed, $f failed"
[ "$f" -eq 0 ]
