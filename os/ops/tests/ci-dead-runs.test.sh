#!/usr/bin/env bash
# Test for ci-dead-runs.sh with a stubbed gh. Run: bash os/ops/tests/ci-dead-runs.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${CI_DEAD_RUNS_SH:-$HERE/ci-dead-runs.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
LIVE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
DEAD=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export GH_BIN="$T/gh" CASE_DIR="$T" LIVE DEAD DEAD_RUNS_WAIT=2 DEAD_RUNS_STEP=1
# Runs: 1 live PR, 2 dead PR, 3 dead merge group, 4 dead push, 5 dead AI review. 6-11 are workflow_run runs that must never be
# cancelled: a live head, no sha in the title, another repo's name, text after the sha, another workflow, a sha only in head_sha. A run in $T/stuck stays open after its cancel;
# one in $T/unreadable answers with an error; one in $T/slow ends at the second read.
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
D="$CASE_DIR"; all="$*"
id="$(printf '%s' "$all" | sed -n 's#.*/actions/runs/\([0-9]*\).*#\1#p')"
case "$all" in
  *force-cancel*) echo "$id" >> "$D/forced" ;;
  *"-X POST"*"/cancel"*) echo "$id" >> "$D/cancelled" ;;
  *"/pulls?"*) if [ -f "$D/cutoff" ]; then echo "$LIVE"; exit 1; fi; [ -f "$D/noprs" ] || echo "$LIVE" ;;
  *"runs?status=queued"*)
    row() { printf '{"id":%s,"event":"%s","name":"%s","title":"%s","sha":"%s","branch":"b%s"}\n' "$1" "$2" "$3" "$3" "$4" "$1"; }
    row 1 pull_request CI "$LIVE"; row 2 pull_request CI "$DEAD"; row 3 merge_group CI "$DEAD"; row 4 push Deploy "$DEAD"
    row 5 workflow_run "AI review o/r $DEAD" "$LIVE"
    row 6 workflow_run "AI review o/r $LIVE" "$DEAD"; row 7 workflow_run "AI review" "$DEAD"
    row 8 workflow_run "AI review other/repo $DEAD" "$LIVE"; row 9 workflow_run "AI review o/r $DEAD retry" "$LIVE"
    row 10 workflow_run "Notify o/r $DEAD" "$LIVE"; row 11 workflow_run "Deploy" "$DEAD" ;;
  *"runs?status="*) : ;;
  *"/jobs?"*) echo "Merge queue gate" ;;
  *"/actions/runs/"*)
    if grep -qx "$id" "$D/unreadable" 2>/dev/null; then exit 1; fi
    if grep -qx "$id" "$D/stuck" 2>/dev/null; then echo queued; exit 0; fi
    if grep -qx "$id" "$D/slow" 2>/dev/null; then : > "$D/slow"; echo in_progress; exit 0; fi
    echo completed ;;
esac
STUB
chmod +x "$T/gh"
fail=0; n=0
check() { n=$((n + 1)); if ! eval "$2"; then echo "FAIL $1: rc=$rc out=$out"; fail=$((fail + 1)); fi; }
run() { out="$(bash "$SUT" o/r "$@" 2>&1)"; rc=$?; }
reset() { rm -f "$T/cancelled" "$T/forced" "$T/stuck" "$T/slow" "$T/unreadable" "$T/noprs" "$T/cutoff"; }

reset; run
check "a dry run cancels nothing" '[ $rc -eq 0 ] && [ ! -f "$T/cancelled" ]'
reset; run --apply
check "only the dead PR and AI review runs are cancelled" '[ $rc -eq 0 ] && [ "$(sort "$T/cancelled" | tr "\n" " ")" = "2 5 " ]'
check "nothing is reported when every run ended" '! printf "%s" "$out" | grep -q "STILL OPEN"'
reset; echo 2 > "$T/stuck"; run --apply
check "a run that outlives its cancel is reported with its open job, exit 3" \
  '[ $rc -eq 3 ] && printf "%s" "$out" | grep -q "STILL OPEN after a cancel: run 2 .*Merge queue gate"'
check "the run that did end is not reported" '! printf "%s" "$out" | grep -q "run 5 "'
check "it never force-cancels" '[ ! -f "$T/forced" ]'
reset; echo 2 > "$T/slow"; run --apply
check "a run that ends within the wait is not reported" '[ $rc -eq 0 ]'
reset; echo 5 > "$T/unreadable"; run --apply
check "a run that cannot be read counts as still open" '[ $rc -eq 3 ] && printf "%s" "$out" | grep -q "run 5 "'
reset; : > "$T/noprs"; run --apply
check "an empty open-PR list cancels nothing" '[ $rc -eq 2 ] && [ ! -f "$T/cancelled" ]'
reset; : > "$T/cutoff"; run --apply
check "a cut-off open-PR list cancels nothing" '[ $rc -eq 2 ] && [ ! -f "$T/cancelled" ]'

echo "ci-dead-runs: $((n - fail))/$n passed"
[ "$fail" -eq 0 ]
