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
  env MERGE_GATE_NOW=2026-06-15 "$@" MERGE_GATE_VIEW_CMD="cat $T/view.json" MERGE_GATE_REQUIRED_JSON='["Gate"]' MERGE_GATE_LABELS_CMD="cat $labels" \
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
# ---- D07-023 freeze calendar (main-CI check off so only the calendar decides)
cp "$ROOT/ops/freeze.json" "$T/freeze.json"; echo hotfix > "$T/labels-hot"; echo '{ not json' > "$T/freeze-bad.json"
echo '{"bypassLabels":["fixes-main","hotfix"],"windows":[{"name":"Test Sale","from":"2026-12-10","to":"2026-12-12"}]}' > "$T/freeze-t.json"
fz() { run_label "$1" "$2" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FREEZE_FILE="$3" MERGE_GATE_NOW="$4"; }
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(fz "$script" "$T/labels-none" "$T/freeze-t.json" 2026-12-11)"; rc=$?
  [ "$rc" = 1 ] && grep -q "peak freeze (Test Sale until 2026-12-12)" <<<"$out" && ok "$n: feature PR refused inside a freeze window (exit 1)" || no "$n: freeze did not refuse (rc=$rc): $out"
  out="$(fz "$script" "$T/labels-none" "$T/freeze-t.json" 2026-12-12)"; rc=$?
  [ "$rc" = 1 ] && ok "$n: the last day of the window is inside it" || no "$n: window end exclusive (rc=$rc)"
  out="$(fz "$script" "$T/labels-fix" "$T/freeze-t.json" 2026-12-11)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: fixes-main passes inside the window" || no "$n: fixes-main refused in freeze (rc=$rc)"
  out="$(fz "$script" "$T/labels-hot" "$T/freeze-t.json" 2026-12-11)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: hotfix passes inside the window" || no "$n: hotfix refused in freeze (rc=$rc)"
  out="$(fz "$script" "$T/labels-none" "$T/freeze-t.json" 2026-12-13)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: day after the window merges" || no "$n: refused outside the window (rc=$rc)"
  out="$(fz "$script" "$T/labels-none" "$T/freeze-bad.json" 2026-12-11)"; rc=$?
  [ "$rc" = 2 ] && grep -q "cannot be parsed" <<<"$out" && ok "$n: unparseable calendar fails closed (exit 2, nothing merged)" || no "$n: bad calendar did not fail closed (rc=$rc): $out"
  out="$(fz "$script" "$T/labels-none" "$T/freeze.json" 2026-11-27)"; rc=$?
  [ "$rc" = 1 ] && grep -q "White Friday 2026" <<<"$out" && ok "$n: shipped ops/freeze.json freezes White Friday 2026" || no "$n: shipped calendar missed White Friday (rc=$rc)"
  out="$(fz "$script" "$T/labels-none" "$T/freeze.json" 2026-06-15)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: shipped calendar is open on an ordinary day" || no "$n: ordinary day frozen (rc=$rc)"
done
for w in "Ramadan" "Eid al-Fitr" "Eid al-Adha" "White Friday" "11.11"; do
  grep -q "\"name\": \"$w" "$ROOT/ops/freeze.json" && ok "ops/freeze.json has a $w window" || no "ops/freeze.json lacks $w"
done
echo "merge-gate-canon: $p passed, $f failed"
[ "$f" -eq 0 ]
