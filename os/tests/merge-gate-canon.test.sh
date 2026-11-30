#!/usr/bin/env bash
# Canon guards inside merge-gate.sh itself (M02 red main; D07-023 freeze and D05-002 review separation are added to the same block).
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
echo "merge-gate-canon: $p passed, $f failed"
[ "$f" -eq 0 ]
