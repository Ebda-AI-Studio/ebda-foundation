#!/usr/bin/env bash
# The merge step of merge-gate.sh, both copies, against a fake `gh` on PATH (no network, not a dry run).
#   no merge queue  -> `gh pr merge <pr> --repo R --squash --delete-branch --match-head-commit <sha>` (today's behaviour)
#   merge queue on  -> FULL 40-char sha, NO --delete-branch (GitHub refuses -d with a queue), exit 0 only when isInMergeQueue is true.
# Usage: bash os/tests/merge-gate-queue.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.claude/handoff" "$T/bin"
FULL=aaaaaaa1bbbbbbb2cccccccc3ddddddd4eeeeeee
SHORT=aaaaaaa1bbbbbbb2
MOVED=aaaaaaa1bbbbbbb2ffffffff9999999988888888
cat > "$T/view.json" <<J
{"state":"OPEN","headRefOid":"$FULL","mergeable":"MERGEABLE","statusCheckRollup":[{"__typename":"CheckRun","name":"Gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T08:00:00Z","completedAt":"2026-11-30T08:01:00Z"}]}
J
cat > "$T/view-short.json" <<J
{"state":"OPEN","headRefOid":"$SHORT","mergeable":"MERGEABLE","statusCheckRollup":[{"__typename":"CheckRun","name":"Gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T08:00:00Z","completedAt":"2026-11-30T08:01:00Z"}]}
J
echo '[{"workflowName":"CI","conclusion":"success","headSha":"greengreen00","createdAt":"2026-11-30T07:00:00Z"}]' > "$T/main-green.json"
echo "{\"state\":\"OPEN\",\"headRefOid\":\"$FULL\",\"mergeable\":\"MERGEABLE\",\"statusCheckRollup\":[]}" > "$T/view-nochecks.json"
echo "{\"state\":\"OPEN\",\"headRefOid\":\"$FULL\",\"mergeable\":\"MERGEABLE\",\"statusCheckRollup\":[{\"__typename\":\"CheckRun\",\"name\":\"Gate\",\"status\":\"IN_PROGRESS\",\"conclusion\":\"\"}]}" > "$T/view-running.json"
: > "$T/labels-none"
# A required "AI review" status appears only when the review job gets a runner; its request job reports first.
gate_run='{"__typename":"CheckRun","name":"Gate","status":"COMPLETED","conclusion":"SUCCESS"}'
ask_run='{"__typename":"CheckRun","name":"AI review request","status":"COMPLETED","conclusion":"SUCCESS"}'
echo "{\"state\":\"OPEN\",\"headRefOid\":\"$FULL\",\"mergeable\":\"MERGEABLE\",\"statusCheckRollup\":[$gate_run,$ask_run]}" > "$T/view-review-queued.json"
echo "{\"state\":\"OPEN\",\"headRefOid\":\"$FULL\",\"mergeable\":\"MERGEABLE\",\"statusCheckRollup\":[$gate_run]}" > "$T/view-review-unasked.json"
AI_REQ='["Gate","AI review","AI review request"]'
echo 'review.trusted=voidengineer-911' > "$HOME/.claude/CLAUDE.md"
echo '[{"context":"controller/review","state":"success","description":"session=REVIEWER","creator":{"login":"voidengineer-911"}}]' > "$T/st-ok"
cat > "$T/bin/gh" <<'G'
#!/usr/bin/env bash
# fake gh: logs every call; FAKE_GQL = the isInMergeQueue answer ("true OPEN", "false OPEN", "false MERGED"); FAKE_FULL = what `pr view` resolves
echo "gh $*" >> "$FAKE_LOG"
case "$1 $2" in
  "pr merge") exit "${FAKE_MERGE_RC:-0}" ;;
  "pr view") printf '%s\n' "${FAKE_FULL:-}" ;;
  "api graphql") printf '%s\n' "${FAKE_GQL:-false OPEN}" ;;
esac
exit 0
G
chmod +x "$T/bin/gh"
run() { # run <script> <mq true|false> [extra env...]
  local script="$1" mq="$2"; shift 2
  : > "$T/gh.log"
  env "$@" PATH="$T/bin:$PATH" FAKE_LOG="$T/gh.log" MERGE_GATE_MQ_ON="$mq" MERGE_GATE_MQ_SLEEP=0 \
    MERGE_GATE_VIEW_CMD="cat ${VIEW:-$T/view.json}" MERGE_GATE_REQUIRED_JSON="${REQ:-[\"Gate\"]}" MERGE_GATE_LABELS_CMD="cat $T/labels-none" \
    MERGE_GATE_MAIN_RUNS_CMD="cat $T/main-green.json" MERGE_GATE_MAX_TICKS=2 MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-ok" \
    bash "$script" 7 "$SHORT" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 ${DRY:+--dry-run} 2>&1
}
calls() { grep -c -- "pr $1 7 " "$T/gh.log"; } # how often the gate closed or reopened the PR in the last run
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run "$script" false)"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 0 ] && grep -q -- "pr merge 7 --repo Acme/widget --squash --delete-branch --match-head-commit $FULL" <<<"$log" && ok "$n: no queue keeps --delete-branch" || no "$n: no-queue merge changed (rc=$rc): $log $out"

  out="$(run "$script" true FAKE_FULL=$FULL FAKE_GQL="true OPEN")"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 0 ] && grep -q -- "pr merge 7 --repo Acme/widget --squash --match-head-commit $FULL" <<<"$log" && ! grep -q -- "--delete-branch" <<<"$log" && ok "$n: queue repo merges with the full sha and WITHOUT --delete-branch, exit 0 when queued" || no "$n: queue path wrong (rc=$rc): $log $out"

  out="$(run "$script" true FAKE_FULL=$FULL FAKE_GQL="false OPEN")"; rc=$?
  [ "$rc" != 0 ] && grep -q "NOT confirmed in the merge queue" <<<"$out" && ok "$n: queue repo, not in the queue afterwards -> non-zero" || no "$n: unqueued exit was $rc: $out"

  out="$(run "$script" true FAKE_FULL=$FULL FAKE_GQL="false MERGED")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: queue repo, already merged by the queue -> exit 0" || no "$n: merged exit $rc: $out"

  # TOCTOU: the head moved after the green polls (a fresh `pr view` would answer MOVED). The merge must stay pinned to the EVALUATED sha.
  out="$(run "$script" true FAKE_FULL=$MOVED FAKE_GQL="true OPEN")"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 0 ] && grep -q -- "--match-head-commit $FULL" <<<"$log" && ! grep -q -- "$MOVED" <<<"$log" && ok "$n: queue repo pins the merge to the evaluated sha, never a re-read (moved) head" || no "$n: merge not pinned to the evaluated sha (rc=$rc): $log"

  out="$(VIEW="$T/view-short.json" run "$script" true FAKE_FULL=$FULL FAKE_GQL="true OPEN")"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" != 0 ] && ! grep -q "pr merge" <<<"$log" && ok "$n: queue repo, evaluated sha not a full 40-char oid -> nothing merged" || no "$n: merged on a short evaluated sha (rc=$rc): $log"

  out="$(run "$script" true FAKE_FULL=$FULL FAKE_GQL="true OPEN" FAKE_MERGE_RC=1)"; rc=$?
  [ "$rc" = 1 ] && ok "$n: queue repo, gh pr merge failing propagates" || no "$n: merge failure swallowed (rc=$rc)"

  # No pull_request CI run on the head (a manual run does not count): the gate closes and reopens the PR ONCE to start the run,
  # and if there is still none after another grace it stops with that reason. It never merges such a head. A head that has the
  # run, or a repo without a CI workflow, waits as before.
  echo 'name: CI' > "$T/ci.yml"
  for view in view-nochecks view-running view-review-unasked; do
    out="$(REQ="$AI_REQ" VIEW="$T/$view.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0" MERGE_GATE_NOCI_GRACE_S=0 MERGE_GATE_MAX_TICKS=3)"; rc=$?; log="$(cat "$T/gh.log")"
    [ "$rc" = 1 ] && [ "$(calls close)" = 1 ] && [ "$(calls reopen)" = 1 ] && grep -q "no pull_request CI run on this head" <<<"$out" && ! grep -q "pr merge" <<<"$log" && ok "$n: $view, no pull_request CI run: reopened once, then stops with the reason" || no "$n: $view, not reopened once and stopped (rc=$rc): $log $out"
  done
  # the reopen starts the run: the gate goes on waiting for it instead of refusing
  out="$(VIEW="$T/view-nochecks.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="grep -q 'pr reopen' '$T/gh.log' && echo 1 || echo 0" MERGE_GATE_NOCI_GRACE_S=0 MERGE_GATE_MAX_TICKS=4)"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 2 ] && [ "$(calls close)" = 1 ] && [ "$(calls reopen)" = 1 ] && ! grep -q "pr merge" <<<"$log" && ok "$n: a run started by the reopen is waited for" || no "$n: did not wait for the new run (rc=$rc): $log $out"
  out="$(DRY=1 VIEW="$T/view-nochecks.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0" MERGE_GATE_NOCI_GRACE_S=0)"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 1 ] && ! grep -q "pr close\|pr reopen\|pr merge" <<<"$log" && ok "$n: a dry run stops and closes nothing" || no "$n: dry run touched the PR (rc=$rc): $log $out"
  out="$(VIEW="$T/view-nochecks.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0")"; rc=$?
  [ "$rc" = 2 ] && ok "$n: a fresh head gets time for its run to appear" || no "$n: stopped at once (rc=$rc): $out"
  out="$(VIEW="$T/view-running.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 1" MERGE_GATE_NOCI_GRACE_S=0)"; rc=$?
  [ "$rc" = 2 ] && ok "$n: a head with a pull_request CI run is waited for" || no "$n: stopped a head with a CI run (rc=$rc): $out"
  out="$(VIEW="$T/view-running.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="false" MERGE_GATE_NOCI_GRACE_S=0)"; rc=$?
  [ "$rc" = 2 ] && ok "$n: an unreadable run list waits" || no "$n: stopped on an unreadable run list (rc=$rc): $out"
  sed 's/"MERGEABLE"/"CONFLICTING"/' "$T/view-nochecks.json" > "$T/view-conflict.json"
  out="$(VIEW="$T/view-conflict.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0" MERGE_GATE_NOCI_GRACE_S=0)"; rc=$?
  # the os copy refuses a conflict in its own check, before the CI run is looked at, with its own words
  [ "$rc" = 1 ] && grep -qE "merge conflict: resolve it|conflicts with main" <<<"$out" && ! grep -q "close and reopen" <<<"$out" && [ "$(calls close)" = 0 ] && ok "$n: a conflicting PR is told to resolve the conflict and is not closed" || no "$n: wrong reason on a conflict (rc=$rc): $out"
  echo 'name: ci' > "$T/ci.yml"
  out="$(VIEW="$T/view-running.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0" MERGE_GATE_NOCI_GRACE_S=0 MERGE_GATE_MAX_TICKS=3)"; rc=$?
  [ "$rc" = 1 ] && ok "$n: a workflow named ci counts as CI" || no "$n: lower-case workflow name missed (rc=$rc): $out"
  rm "$T/ci.yml"
  out="$(VIEW="$T/view-running.json" run "$script" false MERGE_GATE_CI_RUNS_CMD="echo 0" MERGE_GATE_NOCI_GRACE_S=0)"; rc=$?
  [ "$rc" = 2 ] && ok "$n: a repo without a CI workflow is not stopped" || no "$n: stopped without a CI workflow (rc=$rc): $out"

  # G56: a head with no CI run at all is closed and reopened ONCE (never merged); not before the limit, never for a running check.
  out="$(VIEW="$T/view-nochecks.json" run "$script" false MERGE_GATE_NOCI_MIN=0 MERGE_GATE_MAX_TICKS=3)"; rc=$?; log="$(cat "$T/gh.log")"
  [ "$rc" = 2 ] && [ "$(grep -c -- "pr close 7 " <<<"$log")" = 1 ] && [ "$(grep -c -- "pr reopen 7 " <<<"$log")" = 1 ] && ! grep -q "pr merge" <<<"$log" && ok "$n: no CI run for the head: closed and reopened once, nothing merged" || no "$n: no-CI head not retriggered once (rc=$rc): $log $out"
  out="$(VIEW="$T/view-nochecks.json" run "$script" false MERGE_GATE_MAX_TICKS=3)"; log="$(cat "$T/gh.log")"
  ! grep -q "pr close" <<<"$log" && ok "$n: no retrigger before the time limit" || no "$n: retriggered too early: $log"
  out="$(VIEW="$T/view-running.json" run "$script" false MERGE_GATE_NOCI_MIN=0 MERGE_GATE_MAX_TICKS=3)"; log="$(cat "$T/gh.log")"
  ! grep -q "pr close" <<<"$log" && ok "$n: a running check is not a missing CI run" || no "$n: closed a PR whose checks are running: $log"
  out="$(REQ="$AI_REQ" VIEW="$T/view-review-queued.json" run "$script" false MERGE_GATE_NOCI_MIN=0 MERGE_GATE_MAX_TICKS=3)"; log="$(cat "$T/gh.log")"
  grep -q "explicit SUCCESS: AI review" <<<"$out" && ! grep -q "pr close\|pr merge" <<<"$log" && ok "$n: a review waiting for its runner (request reported) is waited for, not restarted" || no "$n: restarted or not waiting on a queued review: $log $out"
  out="$(REQ="$AI_REQ" VIEW="$T/view-review-unasked.json" run "$script" false MERGE_GATE_NOCI_MIN=0 MERGE_GATE_MAX_TICKS=3)"; log="$(cat "$T/gh.log")"
  [ "$(grep -c -- "pr close 7 " <<<"$log")" = 1 ] && [ "$(grep -c -- "pr reopen 7 " <<<"$log")" = 1 ] && ok "$n: no review request either: closed and reopened once" || no "$n: a missing review request was not retriggered: $log $out"
done
echo "merge-gate-queue: $p passed, $f failed"
[ "$f" = 0 ]
