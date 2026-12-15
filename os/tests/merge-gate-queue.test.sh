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
: > "$T/labels-none"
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
  # a fixed ordinary day, never the real date: inside a peak-freeze window the real date made this suite red
  env MERGE_GATE_NOW=2026-06-15 "$@" PATH="$T/bin:$PATH" FAKE_LOG="$T/gh.log" MERGE_GATE_MQ_ON="$mq" MERGE_GATE_MQ_SLEEP=0 \
    MERGE_GATE_VIEW_CMD="cat ${VIEW:-$T/view.json}" MERGE_GATE_REQUIRED_JSON='["Gate"]' MERGE_GATE_LABELS_CMD="cat $T/labels-none" \
    MERGE_GATE_MAIN_RUNS_CMD="cat $T/main-green.json" MERGE_GATE_MAX_TICKS=2 \
    bash "$script" 7 "$SHORT" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 2>&1
}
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
done
echo "merge-gate-queue: $p passed, $f failed"
[ "$f" = 0 ]
