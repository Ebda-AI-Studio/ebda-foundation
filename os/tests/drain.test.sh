#!/usr/bin/env bash
# ops/drain.sh against a stubbed gh, merge gate and curl: off-by-default, green-only, risky hold, gate backoff, stop file, lock,
# stall -> one finding -> cleared snapshot, unreadable GitHub is not a stall.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DRAIN="$ROOT/os/ops/drain.sh"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.claude/handoff" "$T/bin" "$T/checkout"
export OS_STATE_DIR="$T/state" OS_LOCK_DIR="$T/locks" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/none.services"
export PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin"
SD="$OS_STATE_DIR/drain"
export DRAIN_LIST_BACKOFF="0 0 0" RERUN_WAIT=0 RERUN_VERIFY_SLEEP=0 STARVE_SLEEP=0 PRS_FILE="$T/prs.json" GATE_LOG="$T/gate.log" GATE_RC=0 POST_LOG="$T/post.log" MAIN_RUNS="$T/main-runs.json" RERUN_LOG="$T/rerun.log" T

# gh stub: pr list -> $PRS_FILE; run list -> main runs ($MAIN_RUNS) or, with --commit SHA, $T/runs-SHA.json; run rerun -> $RERUN_LOG;
# api compare -> {"ahead_by": $AHEAD}; api commits/SHA/statuses -> $T/status-SHA.json ([] when absent; STATUS_FAIL=1 = API error)
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
[ -n "${GH_FAIL:-}" ] && exit 1
[ -n "${GH_HANG:-}" ] && exec sleep 30
[ -f "$T/net-down" ] && exit 1
case "$*" in "pr list"*statusCheckRollup*) [ -n "${BIG_LIST_504:-}" ] && { echo "HTTP 504: 504 Gateway Timeout (https://api.github.com/graphql)" >&2; exit 1; } ;; esac
case "$1 $2" in
  "pr list") n="$(cat "$T/list-fails" 2>/dev/null || echo 0)"; [ "$n" -gt 0 ] && { echo $((n - 1)) > "$T/list-fails"; exit 1; } ;;
  "pr view") [ "${VIEW_FAIL:-}" = "$3" ] && exit 1
    # the last look before a merge asks for state,isDraft,baseRefName,headRefOid,labels: PREMERGE_FAIL = API error, PREMERGE_BODY = a raw answer
    case "$*" in *"--json state"*) [ -n "${PREMERGE_FAIL:-}" ] && exit 1; [ -n "${PREMERGE_BODY+x}" ] && { printf '%s\n' "$PREMERGE_BODY"; exit 0; } ;; esac
    exec python3 -I -c 'import json,sys
want = sys.argv[3].split(",")
dflt = {"state": "OPEN", "baseRefName": "main"}
print(json.dumps(next({k: p.get(k, dflt.get(k)) for k in want} for p in json.load(open(sys.argv[1])) if p["number"] == int(sys.argv[2]))))' "$PRS_FILE" "$3" "$(a=("$@"); for ((i=0;i<${#a[@]};i++)); do [ "${a[i]}" = --json ] && echo "${a[i+1]}"; done)" ;;
  "pr merge") echo "$*" >> "$T/merge.log"; exit 0 ;;
  "api graphql") [ -n "${QUEUE_FAIL:-}" ] && exit 1; cat "$T/queue.json" 2>/dev/null || echo '{"data":{"repository":{"mergeQueue":null}}}'; exit 0 ;;
esac
case "$1 $2" in
  "pr list") case "$*" in *headRefName,headRefOid*) cat "$T/open-pairs.txt" 2>/dev/null ;; *--label*headRefName*) cat "$T/fixes-branches.txt" 2>/dev/null ;; *--label*) cat "$T/fixes-list.txt" 2>/dev/null ;; *number,headRefName*) cat "$T/pr-order.txt" 2>/dev/null ;; *) cat "$PRS_FILE" ;; esac ;;
  "run cancel") case " ${GHOST_IDS:-} " in *" $3 "*) echo "HTTP 409: Cannot cancel a workflow run that is completed" >&2; exit 1 ;; esac; case " ${FLAKY_IDS:-} " in *" $3 "*) echo "HTTP 502: Bad Gateway" >&2; exit 1 ;; esac; echo "$*" >> "$RERUN_LOG"; echo "completed $(cut -d' ' -f2 "$T/rs-$3" 2>/dev/null || echo 1)" > "$T/rs-$3" ;;
  "run view") case "$*" in *"--json jobs"*) cat "$T/mgjob-$3.txt" 2>/dev/null; exit 0 ;; esac
    rs="$(cat "$T/rs-$3" 2>/dev/null || echo "completed 1")"; case "$*" in *status,attempt*) echo "$rs" ;; *"json status"*) echo "${rs% *}" ;; *"json attempt"*) [ -n "${RUNVIEW_FAIL_ATTEMPT:-}" ] && exit 1; echo "${rs#* }" ;; esac ;;
  "run list") [ -n "${MAIN_FAIL:-}" ] && exit 1
    # like GitHub: --commit SHA filters server-side; otherwise only the newest --limit runs of the whole repo come back
    case "$*" in *"--workflow AI review"*) c=""; l=20; a=("$@"); for ((i=0;i<${#a[@]};i++)); do [ "${a[i]}" = --commit ] && c="${a[i+1]}"; [ "${a[i]}" = --limit ] && l="${a[i+1]}"; done
      python3 -I -c 'import json,sys
rs=json.load(open(sys.argv[1])) if len(sys.argv)>1 and sys.argv[1] else []
c,l=sys.argv[2],int(sys.argv[3])
if c: rs=[r for r in rs if r.get("headSha")==c]
print(json.dumps(rs[:l]))' "$T/review-runs.json" "$c" "$l" 2>/dev/null || echo '[]'; exit 0 ;; esac
    case "$*" in *"--event merge_group"*) [ -n "${MG_FAIL:-}" ] && exit 1; cat "$T/mg-runs.json" 2>/dev/null || echo '[]'; exit 0 ;; esac
    case "$*" in *--status*queued*) cat "$T/queued.json" 2>/dev/null || echo '[]'; exit 0 ;; esac
    sha=""; while [ $# -gt 0 ]; do [ "$1" = --commit ] && sha="$2"; shift; done
    if [ -n "$sha" ]; then cat "$T/runs-$sha.json" 2>/dev/null || echo '[]'; else cat "$MAIN_RUNS"; fi ;;
  "run rerun") echo "$*" >> "$RERUN_LOG"
    case " ${REFUSE_RERUN:-} " in *" $3 "*) ;; *) a="$(cut -d' ' -f2 "$T/rs-$3" 2>/dev/null || echo 1)"; echo "queued $((a + 1))" > "$T/rs-$3" ;; esac ;;
  "api repos"*|"api "*)
    case "$2" in
      */actions/runs/*/jobs*) [ -n "${NJOBS_FAIL:-}" ] && exit 1; id="${2#*/runs/}"; cat "$T/njobs-${id%%/*}.json" 2>/dev/null || exit 1 ;;
      */compare/*) echo "{\"ahead_by\": ${AHEAD:-0}}" ;;
      */commits/main) [ -n "${TIP_FAIL:-}" ] && exit 1; echo "${TIP:-}" ;;
      */git/commits/*) [ -n "${TREE_FAIL:-}" ] && exit 1; cat "$T/tree-${2##*/}.txt" 2>/dev/null ;;
      */statuses) [ -n "${STATUS_FAIL:-}" ] && exit 1; n="${2#*/commits/}"; cat "$T/status-${n%/statuses}.json" 2>/dev/null || echo '[]' ;;
      *) echo '{}' ;;
    esac ;;
  *) exit 1 ;;
esac
STUB
cat > "$T/bin/curl" <<'STUB'
#!/bin/bash
for a in "$@"; do case "$a" in @*) cat "${a#@}" >> "$POST_LOG"; echo >> "$POST_LOG" ;; esac; done
exit 0
STUB
cat > "$T/gate.sh" <<'STUB'
#!/bin/bash
[ -z "${REVIEWED_MERGE_ACTIVE:-}" ] && echo "$*" >> "$GATE_LOG"   # the hand-over call of reviewed-merge.sh is not a second gate run
# GATE_FLIP_MAIN=<main-runs file content>: the gate leaves main in that state (main turns red / pending while a gate runs)
[ -n "${GATE_FLIP_MAIN:-}" ] && printf '%s' "$GATE_FLIP_MAIN" > "$MAIN_RUNS"
# GATE_EVAL=1: run the merge step the way the real gate does; GATE_FLIP_STATUS / GATE_FLIP_PRS / GATE_TOUCH / GATE_RM: things change while the gate polls
[ -n "${GATE_FLIP_STATUS:-}" ] && printf '%s' "$GATE_FLIP_STATUS" > "$T/status-$2.json"
[ -n "${GATE_FLIP_PRS:-}" ] && printf '%s' "$GATE_FLIP_PRS" > "$PRS_FILE"
[ -n "${GATE_TOUCH:-}" ] && touch "$GATE_TOUCH"
[ -n "${GATE_RM:-}" ] && rm -f "$GATE_RM"
if [ -n "${GATE_EVAL:-}" ]; then
  pr="$1"; sha="$2"; repo="$4"
  if [ -n "${MERGE_GATE_MERGE_CMD:-}" ]; then eval "$MERGE_GATE_MERGE_CMD"; exit $?; fi
  # called again by reviewed-merge.sh without MERGE_GATE_MERGE_CMD: the repo's OWN final step (the Store's gate queues, the others merge pinned)
  echo "handover $*" >> "$T/handover.log"
  if [ -f scripts/ci/merge-queue-enqueue.sh ]; then bash scripts/ci/merge-queue-enqueue.sh "$repo" "$pr" "$sha"; exit $?; fi
  gh pr merge "$pr" --repo "$repo" --squash --delete-branch --match-head-commit "$sha"; exit $?
fi
exit "${GATE_RC:-0}"
STUB
chmod +x "$T/bin/gh" "$T/bin/curl" "$T/gate.sh"

# pr <num> <sha> <checks:green|pending|red|none> [labels,comma] [mergeable] [draft]
pr() {
  python3 -I - "$@" <<'PY'
import json, sys
n, sha, checks = int(sys.argv[1]), sys.argv[2], sys.argv[3]
labels = [x for x in (sys.argv[4] if len(sys.argv) > 4 else "").split(",") if x]
mer = sys.argv[5] if len(sys.argv) > 5 else "MERGEABLE"
draft = (sys.argv[6] if len(sys.argv) > 6 else "") == "draft"
roll = {"green": [{"status": "COMPLETED", "conclusion": "SUCCESS"}], "pending": [{"status": "IN_PROGRESS", "conclusion": ""}],
        "red": [{"status": "COMPLETED", "conclusion": "FAILURE"}], "none": []}[checks]
print(json.dumps({"number": n, "headRefOid": sha, "mergeable": mer, "isDraft": draft, "statusCheckRollup": roll, "labels": [{"name": l} for l in labels]}))
PY
}
prs() { { echo '['; local first=1; for j in "$@"; do [ "$first" = 1 ] || echo ','; echo "$j"; first=0; done; echo ']'; } > "$PRS_FILE"; }
# unique repo slug per run: drain.sh `gate_running` is a host-wide pgrep on "merge-gate.sh <pr> .*--repo <repo> ", and merge-gate.test.sh
# runs real "merge-gate.sh 1 ... --repo o/r" processes; with o/r a concurrent suite on the same runner made every gate look "already running" (main CI red 2026-11-15)
REPO_SLUG="drain-test-$$/r"
run() { bash "$DRAIN" --repo "$REPO_SLUG" --dir "$T/checkout" --gate "$T/gate.sh" --name r --once "$@" 2>&1; }
main_runs() { echo "$1" > "$MAIN_RUNS"; }   # newest first: id sha status conclusion attempt
mr() { printf '{"databaseId":%s,"headSha":"%s","status":"%s","conclusion":"%s","attempt":%s}' "$1" "$2" "$3" "$4" "${5:-1}"; }
reset() { rm -rf "$T/merge.log" "$T/handover.log""$T/queue.json" "$T/list-fails" "$T/net-down" "$SD" "$GATE_LOG" "$POST_LOG" "$RERUN_LOG" "$T/locks" "$HOME/.claude/handoff/drain.stop" "$T"/status-*.json "$T"/runs-*.json "$T/fixes-list.txt" "$T/fixes-branches.txt" "$T/pr-order.txt" "$T/queued.json" "$T/open-pairs.txt" "$T"/rs-* "$T"/mg-runs.json "$T"/mgjob-*.txt "$T"/tree-*.txt "$T"/njobs-*.json; : > "$GATE_LOG"; mkdir -p "$SD"; GATE_RC=0; unset GH_FAIL LIST60_FAIL MAIN_FAIL GHOST_IDS FLAKY_IDS REFUSE_RERUN STATUS_FAIL MG_FAIL TIP_FAIL TREE_FAIL TIP NJOBS_FAIL; AHEAD=0; export AHEAD
  main_runs "[$(mr 900 m000000aa completed success)]"; }
on() { touch "$SD/r.enabled"; }
# money fixtures (Ruling MONEY-SHA-1): the controller's commit status on a head sha. money_ok SHA [state] [created_at]
money_ok() { echo "[{\"context\":\"controller/money-review\",\"state\":\"${2:-success}\",\"created_at\":\"${3:-2026-11-16T10:00:00Z}\",\"creator\":{\"login\":\"${4:-voidengineer-911}\"}}]" > "$T/status-$1.json"; }
# review runs of the AI-review workflow (newest first): runs <json>... ; run1 <sha> <conclusion>
runs() { { echo '['; local first=1; for j in "$@"; do [ "$first" = 1 ] || echo ','; echo "$j"; first=0; done; echo ']'; } > "$T/review-runs.json"; }
run1() { echo "{\"headSha\":\"$1\",\"status\":\"completed\",\"conclusion\":\"$2\"}"; }
calls() { wc -l < "$GATE_LOG" | tr -d ' '; }

reset; prs "$(pr 1 aaaaaaa1 green)"
run >/dev/null; [ "$(calls)" = 0 ] && ok "off until the enabled marker exists: no gate call" || no "ran while off"
# F-DRAIN-1: the idle line is logged once per 24h, not on every 5-minute launchd tick.
reset; prs "$(pr 1 aaaaaaa1 green)"
o1="$(run)"; o2="$(run)"
[ "$(printf '%s\n%s\n' "$o1" "$o2" | grep -c 'not switched over')" = 1 ] && ok "off-by-default idle line logged once, not per tick" || no "idle line repeated ($o1 / $o2)"
touch -t 202001010000 "$SD/r.idle-logged"; o3="$(run)"
grep -q 'not switched over' <<<"$o3" && ok "idle line logged again once the 24h marker is stale" || no "no re-log after 24h"

reset; on; prs "$(pr 1 aaaaaaa1 green)"
run >/dev/null; [ "$(calls)" = 1 ] && grep -q "^1 aaaaaaa1 --repo $REPO_SLUG " "$GATE_LOG" && ok "green+mergeable PR goes through the gate, head pinned, --repo passed" || no "green PR not gated ($(cat "$GATE_LOG"))"

reset; on; prs "$(pr 1 a1 pending)" "$(pr 2 a2 red)" "$(pr 3 a3 none)" "$(pr 4 a4 green '' CONFLICTING)" "$(pr 5 a5 green '' MERGEABLE draft)"
run >/dev/null; [ "$(calls)" = 0 ] && ok "pending / red / zero-check / conflicting / draft PRs are never gated" || no "gated a non-green PR"

reset; on; prs "$(pr 1 a1 green risky-path)"
run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "risky PR without ai-review-passed is held" || no "risky PR gated unreviewed"
prs "$(pr 1 a1 green risky-path,ai-review-passed)"; runs "$(run1 a1 success)"
run --hold-risky >/dev/null; [ "$(calls)" = 1 ] && ok "risky PR with ai-review-passed (and a clean review run at head) is gated" || no "reviewed risky PR not gated"
# money gate is UNCONDITIONAL: even without --hold-risky a risky PR lacking money-review-passed is never merged
reset; on; prs "$(pr 1 a1 green risky,ai-review-passed)"
run >/dev/null; [ "$(calls)" = 0 ] && ok "no --hold-risky: risky PR without money-review-passed is NOT merged" || no "money gate bypassed without --hold-risky"
prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1
run >/dev/null; [ "$(calls)" = 1 ] && ok "no --hold-risky: risky PR with money-review-passed is merged" || no "risky with money-review-passed not merged"
# money gate (per label): `risky` needs money-review-passed, ai-review-passed alone is not enough
reset; on; prs "$(pr 1 a1 green risky,ai-review-passed)"
run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "risky + ai-review-passed WITHOUT money-review-passed is held (not merged)" || no "money gate open: risky merged without money-review-passed"
prs "$(pr 1 a1 green risky,risky-path,money-review-passed)"
run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "risky + risky-path + money-review-passed but NO ai-review-passed is held (gates AND)" || no "gate collapse: merged without ai-review-passed"
prs "$(pr 1 a1 green risky,ai-review-passed,money-review-passed)"; money_ok a1
run --hold-risky >/dev/null; [ "$(calls)" = 1 ] && ok "risky + both reviews is gated/merged" || no "risky with money-review-passed not gated"
reset; on; prs "$(pr 1 a1 green risky-path)"
run >/dev/null; [ "$(calls)" = 1 ] && ok "without --hold-risky the label does not hold" || no "held without --hold-risky"

reset; on; prs "$(pr 1 a1 green)"; GATE_RC=1 run >/dev/null; GATE_RC=1 run >/dev/null
[ "$(calls)" = 1 ] && ok "a failed gate is not retried on the same head inside 10 minutes" || no "gate retried ($(calls) calls)"
prs "$(pr 1 a1b green)"; GATE_RC=1 run >/dev/null; [ "$(calls)" = 2 ] && ok "a new head is gated again" || no "new head not gated"

reset; on; prs "$(pr 1 a1 green)"; touch "$SD/r.stop"; run >/dev/null; [ "$(calls)" = 0 ] && ok "stop file halts" || no "ran with stop file"
reset; on; prs "$(pr 1 a1 green)"; touch "$HOME/.claude/handoff/drain.stop"; run >/dev/null; [ "$(calls)" = 0 ] && ok "global drain.stop halts" || no "ran with global stop"

reset; on; prs "$(pr 1 a1 green)"
sleep 30 & HOLDER=$!; mkdir -p "$T/locks/drain-r"; echo "$HOLDER" > "$T/locks/drain-r/pid"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a live lock holder: second instance does nothing" || no "ran despite a live lock"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
rm -rf "$T/locks"; mkdir -p "$T/locks/drain-r-pr1"; sleep 30 & HOLDER=$!; echo "$HOLDER" > "$T/locks/drain-r-pr1/pid"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a per-PR lock held elsewhere: that PR is skipped" || no "double gating on one PR"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null

# stall: eligible PR, gate keeps failing, no progress for 2 h -> exactly the stall finding, then a cleared snapshot
reset; on; prs "$(pr 1 a1 green)"; export OS_BRAIN_URL=http://brain.test INGEST_TOKEN=tok
echo $(( $(date +%s) - 7200 )) > "$SD/r.progress"
GATE_RC=1 run --stall-min 60 >/dev/null
grep -q '"kind": "drain-stall"' "$POST_LOG" && grep -q '"source": "drain-r"' "$POST_LOG" && grep -q '"stalled":true' "$SD/r.heartbeat" && ok "60+ min without progress while a green PR waits: drain-stall finding posted, heartbeat says stalled" || no "no stall finding ($(cat "$POST_LOG" 2>/dev/null | head -c 200))"
: > "$POST_LOG"; GATE_RC=1 run --stall-min 60 >/dev/null
[ ! -s "$POST_LOG" ] && ok "an unchanged stall is not re-posted inside 10 minutes (the brain alerts once)" || no "stall re-posted"
prs "$(pr 1 a1 pending)"; run --stall-min 60 >/dev/null
grep -q '"findings": \[\]' "$POST_LOG" && grep -q '"reconcile"' "$POST_LOG" && ok "nothing waiting: progress, and a snapshot with no findings resolves the stall" || no "stall not cleared ($(head -c 200 "$POST_LOG"))"

reset; on; prs "$(pr 1 a1 green)"; echo $(( $(date +%s) - 7200 )) > "$SD/r.progress"
GH_FAIL=1 run --stall-min 60 >/dev/null
[ ! -s "$POST_LOG" ] && ! grep -q '"stalled":true' "$SD/r.heartbeat" && ok "unreadable GitHub is not judged as a stall" || no "stall judged on unreadable GitHub"

# ---- MONEY-SHA-1: a risky PR merges only with controller/money-review = success on the EXACT head sha; every doubt refuses
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"
run >/dev/null; [ "$(calls)" = 0 ] && ok "risky + label but NO money-review status on the head: held" || no "merged without a status"
money_ok a1; run >/dev/null; [ "$(calls)" = 1 ] && ok "money-review success on the head sha: merged" || no "status success not merged"
reset; on; prs "$(pr 1 a2 green risky,money-review-passed)"; money_ok a1
run >/dev/null; [ "$(calls)" = 0 ] && ok "a status on an OLD head does not cover the new head (a PASS covers one head)" || no "old-head status merged a new head"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo '[{"context":"controller/money-review","state":"success","created_at":"2026-11-16T10:00:00Z","creator":{"login":"voidengineer-911"}},{"context":"controller/money-review","state":"failure","created_at":"2026-11-16T11:00:00Z","creator":{"login":"voidengineer-911"}}]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "the NEWEST money-review status wins: a later failure revokes an earlier success" || no "revoked status merged"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1 pending
run >/dev/null; [ "$(calls)" = 0 ] && ok "a pending money-review status is not a pass" || no "pending merged"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo '[{"context":"ci/other","state":"success","created_at":"2026-11-16T10:00:00Z","creator":{"login":"voidengineer-911"}}]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a success of ANOTHER context is not the money review" || no "other context merged"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1; STATUS_FAIL=1; export STATUS_FAIL
run >/dev/null; [ "$(calls)" = 0 ] && ok "statuses API error: refused (fails closed; it used to fail open)" || no "merged on a statuses API error"
unset STATUS_FAIL
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo '{"message":"Server Error","documentation_url":"x"}' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "an error BODY (not a list) is refused" || no "error body merged"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo '[]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "an empty statuses list is refused" || no "empty list merged"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo 'not json' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "an unparsable body is refused" || no "garbage merged"

# creator allow-list (OS_MONEY_STATUS_CREATORS from os.env, default the personal owner): a PR's own workflow (github-actions[bot]) must not approve itself
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1 success 2026-11-16T10:00:00Z "github-actions[bot]"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a bot-created money-review success is refused (workflow self-approval)" || no "bot status approved"
money_ok a1 success 2026-11-16T10:00:00Z voidengineer-911; run >/dev/null; [ "$(calls)" = 1 ] && ok "an allowed creator's success is accepted" || no "allowed creator refused"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"
echo '[{"context":"controller/money-review","state":"failure","created_at":"2026-11-16T10:00:00Z","creator":{"login":"voidengineer-911"}},{"context":"controller/money-review","state":"success","created_at":"2026-11-16T11:00:00Z","creator":{"login":"github-actions[bot]"}}]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a NEWER success by a non-allowed creator does not override an allowed creator's failure (filter by creator first)" || no "disallowed newer success overrode a failure"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"
echo '[{"context":"controller/money-review","state":"success","created_at":"2026-11-16T10:00:00Z","creator":{"login":"voidengineer-911"}},{"context":"controller/money-review","state":"failure","created_at":"2026-11-16T11:00:00Z","creator":{"login":"github-actions[bot]"}}]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 1 ] && ok "a newer failure by a non-allowed creator does not revoke the controller's success either (only the controller's own rows count)" || no "non-allowed failure revoked"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1
o="$(OS_MONEY_STATUS_CREATORS="" run)"; [ "$(calls)" = 0 ] && grep -q "money creators not configured" <<<"$o" && ok "an EMPTY OS_MONEY_STATUS_CREATORS refuses every risky PR and says why (no literal fallback)" || no "empty allow-list merged or silent"
# UNSET after config load (os-config.sh unavailable / does not define the key): the same refusal, never a literal fallback
X="$T/opsx"; rm -rf "$X"; mkdir -p "$X"; cp -R "$ROOT/os/ops/." "$X/"; grep -v 'OS_MONEY_STATUS_CREATORS' "$ROOT/os/ops/lib/os-config.sh" > "$X/lib/os-config.sh"   # a config that does not define the key (no os.env next to the copy either)
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1
o="$(DRAIN="$X/drain.sh" run)"
[ "$(calls)" = 0 ] && grep -q "money creators not configured" <<<"$o" && ok "OS_MONEY_STATUS_CREATORS UNSET after config load: every risky PR refused with 'money creators not configured' (no literal fallback)" || no "unset creators merged or silent ($(calls) gates)"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; money_ok a1 success 2026-11-16T10:00:00Z someone-else
OS_MONEY_STATUS_CREATORS="someone-else,voidengineer-911" run >/dev/null; [ "$(calls)" = 1 ] && ok "OS_MONEY_STATUS_CREATORS can list several accounts" || no "allow-list override ignored"
reset; on; prs "$(pr 1 a1 green risky,money-review-passed)"; echo '[{"context":"controller/money-review","state":"success","created_at":"2026-11-16T10:00:00Z"}]' > "$T/status-a1.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a status row with no creator is refused" || no "creator-less row approved"

# ---- G74 / main gate
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 902 m2 completed failure),$(mr 901 m1 completed success)]"
run >/dev/null; [ "$(calls)" = 0 ] && ok "newest main run failed: nothing merges (G74)" || no "merged on a red main"
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 902 m2 in_progress ''),$(mr 901 m1 completed success)]"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a main run is in progress: nothing merges" || no "merged while main CI pending"
reset; on; prs "$(pr 1 a1 green)"; MAIN_FAIL=1; export MAIN_FAIL
run >/dev/null; [ "$(calls)" = 0 ] && ok "main CI unreadable: fail closed" || no "merged with main unreadable"
unset MAIN_FAIL
reset; on; prs "$(pr 1 a1 green)"; AHEAD=3; export AHEAD
run >/dev/null; [ "$(calls)" = 0 ] && ok "3 merges already on the last green main: batch full, waits" || no "batch cap ignored"
AHEAD=2; export AHEAD; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)" "$(pr 3 a3 green)"
run >/dev/null; [ "$(calls)" = 1 ] && ok "batch room 1: exactly one PR merges this cycle" || no "batch cap exceeded ($(calls))"
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 902 m2 completed cancelled 1),$(mr 901 m1 completed success)]"
run >/dev/null; [ "$(calls)" = 0 ] && grep -q "^run rerun 902 " "$RERUN_LOG" && ok "newest main commit's run cancelled: nothing merges and the run is re-run (every main commit gets a full run)" || no "cancelled main tip not handled ($(cat "$RERUN_LOG" 2>/dev/null))"
run >/dev/null; [ "$(wc -l < "$RERUN_LOG" | tr -d ' ')" = 1 ] && ok "the main re-run is requested once per run id and attempt" || no "main re-run repeated"
reset; on; prs "$(pr 1 a1 green fixes-main-red)" "$(pr 2 a2 green fixes-main-red)" "$(pr 3 a3 green)"; main_runs "[$(mr 902 m2 completed failure)]"
run >/dev/null; [ "$(calls)" = 1 ] && grep -q "^1 a1 " "$GATE_LOG" && ok "red main: only a fixes-main-red PR merges, one per cycle" || no "fixes-main-red handling wrong ($(cat "$GATE_LOG"))"
reset; on; prs "$(pr 1 a1 green fixes-main-red)"; main_runs "[$(mr 902 m2 in_progress '')]"
run >/dev/null; [ "$(calls)" = 0 ] && ok "pending main: even a fixes-main-red PR waits" || no "fixes-main-red merged while main pending"
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 902 m2 completed failure)]"
run --main-workflow none >/dev/null; [ "$(calls)" = 1 ] && ok "--main-workflow none switches the main checks off" || no "main checks not switchable"

# ---- G47 / DRAIN-HEAL-6/7: heal cancelled runs of otherwise-eligible PRs
cpr() { python3 -I - "$@" <<'PY'
import json, sys
n, sha = int(sys.argv[1]), sys.argv[2]
print(json.dumps({"number": n, "headRefOid": sha, "mergeable": "MERGEABLE", "isDraft": False, "labels": [],
 "statusCheckRollup": [{"name": "CI", "status": "COMPLETED", "conclusion": "SUCCESS"}, {"name": sys.argv[3], "status": "COMPLETED", "conclusion": sys.argv[4]}]}))
PY
}
wr() { echo "[$2]" > "$T/runs-$1.json"; }   # runs on a head
rr() { printf '{"databaseId":%s,"workflowName":"%s","status":"completed","conclusion":"%s","attempt":%s}' "$1" "$2" "$3" "${4:-1}"; }
reset; on; prs "$(cpr 7 h7 'Deploy change label' CANCELLED)"; wr h7 "$(rr 71 CI success),$(rr 72 'Deploy change label' cancelled)"
run >/dev/null; [ "$(calls)" = 0 ] && grep -q "^run rerun 72 .*--failed" "$RERUN_LOG" && ok "a cancelled non-CI workflow ('Deploy change label') is re-run, not only CI (G47)" || no "cancelled label workflow not healed ($(cat "$RERUN_LOG" 2>/dev/null))"
run >/dev/null; [ "$(wc -l < "$RERUN_LOG" | tr -d ' ')" = 1 ] && ok "a run id+attempt is healed once" || no "healed twice"
reset; on; prs "$(cpr 7 h7 'Deploy change label' FAILURE)"; wr h7 "$(rr 72 'Deploy change label' failure)"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "a real failure is never re-run" || no "re-ran a real failure"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; main_runs "[$(mr 902 m2 in_progress ''),$(mr 901 m1 completed success)]"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "no heal while a main run is queued/in progress (DRAIN-HEAL-7)" || no "healed while main pending"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; main_runs "[$(mr 902 m2 completed failure)]"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "no heal while main is red (DRAIN-HEAL-6)" || no "healed while main red"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; AHEAD=3; export AHEAD
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "no heal while the 3-merge batch is full (DRAIN-HEAL-6)" || no "healed with a full batch"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled 20)"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "heal stops at attempt 20" || no "healed past the cap"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)" "$(cpr 8 h8 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; wr h8 "$(rr 82 CI cancelled)"; AHEAD=2; export AHEAD
run >/dev/null; [ "$(wc -l < "$RERUN_LOG" | tr -d ' ')" = 1 ] && grep -q "^run rerun 72 " "$RERUN_LOG" && ok "heal is bounded by the batch room, oldest PR first (DRAIN-HEAL-4)" || no "heal not bounded ($(cat "$RERUN_LOG"))"

# M05: the drain runs at most OS_MAX_BUILDERS (default 2) builders (heal re-runs) per cycle, even when the batch has room for more
reset; on; prs "$(cpr 7 h7 CI CANCELLED)" "$(cpr 8 h8 CI CANCELLED)" "$(cpr 9 h9 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; wr h8 "$(rr 82 CI cancelled)"; wr h9 "$(rr 92 CI cancelled)"; AHEAD=0; export AHEAD
run >/dev/null; [ "$(wc -l < "$RERUN_LOG" | tr -d ' ')" = 2 ] && ok "heal is capped at 2 builders per cycle (M05)" || no "heal not capped at 2 ($(wc -l < "$RERUN_LOG" | tr -d ' ') reruns)"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)" "$(cpr 8 h8 CI CANCELLED)" "$(cpr 9 h9 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; wr h8 "$(rr 82 CI cancelled)"; wr h9 "$(rr 92 CI cancelled)"; AHEAD=0; export AHEAD
run --max-builders 1 >/dev/null; [ "$(wc -l < "$RERUN_LOG" | tr -d ' ')" = 1 ] && ok "--max-builders 1 heals one PR" || no "--max-builders ignored"

# ---- DRAIN-STARVE-1: a run queued >20 min on a fixes-main-red PR head is cancelled and re-queued, once
qr() { printf '{"databaseId":%s,"status":"queued","createdAt":"%s","attempt":%s}' "$1" "$2" "${3:-1}"; }
reset; on; prs; echo "5 hs5" > "$T/fixes-list.txt"; wr hs5 "$(qr 55 2026-11-17T05:14:00Z)"; main_runs "[$(mr 902 m2 completed failure)]"
run >/dev/null; grep -q "^run cancel 55 " "$RERUN_LOG" && grep -q "^run rerun 55 " "$RERUN_LOG" && ok "fixes-main-red run queued >20 min: cancelled then re-run (DRAIN-STARVE-1), even with main red" || no "starved run not requeued ($(cat "$RERUN_LOG" 2>/dev/null))"
run >/dev/null; [ "$(grep -c '^run cancel 55 ' "$RERUN_LOG")" = 1 ] && ok "a starved run id+attempt is requeued once" || no "requeued repeatedly"
reset; on; prs; echo "5 hs5" > "$T/fixes-list.txt"; wr hs5 "$(qr 55 "$(date -u +%Y-%m-%dT%H:%M:%SZ)")"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "a freshly queued fixes-main-red run is left alone" || no "requeued a fresh run"
reset; on; prs; : > "$T/fixes-list.txt"; wr hs5 "$(qr 55 2026-11-17T05:14:00Z)"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "queued runs on non-fixes-main-red heads (ghost runs) are never touched" || no "touched a non-fixes-main-red run"

# ---- MAIN-RED-FREEZE-1: --freeze cancels queued non-fixes-main-red runs while main is red, thaws them when it is green
qd() { printf '{"databaseId":%s,"headBranch":"%s","headSha":"%s","workflowName":"%s","attempt":1}' "$1" "$2" "$3" "$4"; }
reset; on; prs; echo "fix-884" > "$T/fixes-branches.txt"; main_runs "[$(mr 902 m2 completed failure)]"
echo "[$(qd 11 feat-a aaaa1111b 'CI'),$(qd 12 fix-884 bbbb2222c 'CI'),$(qd 13 main mmmm3333d 'CI'),$(qd 14 feat-a aaaa1111b 'AI review')]" > "$T/queued.json"
run --freeze >/dev/null
[ "$(grep -c '^run cancel 11 ' "$RERUN_LOG")" = 1 ] && [ "$(grep -c '^run cancel 14 ' "$RERUN_LOG")" = 1 ] && ! grep -qE "^run cancel (12|13) " "$RERUN_LOG" && ok "main red + --freeze: queued runs of other branches cancelled; the fixes-main-red head and main itself are kept" || no "freeze cancelled the wrong runs ($(cat "$RERUN_LOG" 2>/dev/null))"
[ "$(wc -l < "$SD/r.frozen" | tr -d ' ')" = 2 ] && ok "cancelled runs are recorded for the thaw" || no "frozen record wrong"
run --freeze >/dev/null; [ "$(grep -c '^run cancel 11 ' "$RERUN_LOG")" = 1 ] && ok "a frozen run is not cancelled twice" || no "re-cancelled"
reset; on; prs; : > "$T/fixes-branches.txt"; main_runs "[$(mr 902 m2 completed failure)]"; GHOST_IDS="21"; export GHOST_IDS
echo "[$(qd 21 old-ghost gggg 'CI'),$(qd 22 feat-b hhhh 'CI')]" > "$T/queued.json"
run --freeze >/dev/null; run --freeze >/dev/null
[ "$(grep -c '^run cancel 22 ' "$RERUN_LOG")" = 1 ] && grep -qx 21 "$SD/r.frozen-ghost" && ! grep -q "^21	" "$SD/r.frozen" && ok "a run whose cancel is refused (ghost, 409) is remembered and never recorded for re-run" || no "ghost handling wrong"
reset; on; prs; : > "$T/fixes-branches.txt"; main_runs "[$(mr 902 m2 in_progress ''),$(mr 901 m1 completed success)]"
echo "[$(qd 31 feat-c cccc 'CI')]" > "$T/queued.json"
run --freeze >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "main pending (not red): nothing is frozen" || no "froze while main pending"
reset; on; prs; : > "$T/fixes-branches.txt"; main_runs "[$(mr 902 m2 completed failure)]"
echo "[$(qd 41 feat-d dddd 'CI')]" > "$T/queued.json"
run >/dev/null; [ ! -s "$RERUN_LOG" ] && ok "without --freeze nothing is cancelled (off by default)" || no "froze without the flag"
reset; on; prs; printf 'b1,b2,b3\n' > "$T/pr-order.txt"; printf 'b1=shaaaaa1\nb2=shaaaaa2\nb3=shaaaaa3\n' > "$T/open-pairs.txt"; mkdir -p "$SD"
for b in b3 b2 b1 b9; do printf '%s\t%s\t%s\t%s\t%s\n' "${b:1}0" "$b" sha "CI" 1 >> "$SD/r.frozen"; printf '%s\t%s\t%s\t%s\t%s\n' "${b:1}1" "$b" sha "AI review" 1 >> "$SD/r.frozen"; done
run --freeze --thaw-top 2 >/dev/null
[ "$(grep -cE '^run rerun (10|11|20|21) ' "$RERUN_LOG")" = 4 ] && ! grep -qE "^run rerun (30|31|90|91) " "$RERUN_LOG" && ok "main green: the --thaw-top oldest PRs (b1, b2) are re-run, not the rest" || no "thaw picked the wrong runs ($(cat "$RERUN_LOG" 2>/dev/null | tr '\n' ' '))"
[ "$(sed -n 1p "$RERUN_LOG" | grep -c 'rerun 11 ')" = 1 ] && ok "inside a branch the AI review run is re-run first" || no "AI review not first ($(head -2 "$RERUN_LOG" | tr '\n' ' '))"
[ "$(wc -l < "$SD/r.frozen" | tr -d ' ')" = 4 ] && ok "thawed runs leave the record; the rest wait for a later cycle" || no "record not trimmed"
run --freeze --thaw-top 2 >/dev/null; [ "$(grep -cE '^run rerun (30|31) ' "$RERUN_LOG")" = 2 ] && ok "the next cycle thaws the next batch (b3)" || no "second batch not thawed"

# ---- re-run is VERIFIED (2026-11-17: #811's CI and a main run stayed cancelled because the re-run silently did not take)
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; REFUSE_RERUN="72"; export REFUSE_RERUN
run >/dev/null; [ "$(grep -c '^run rerun 72 ' "$RERUN_LOG")" = 3 ] && [ ! -f "$SD/r.healed-72-a1" ] && ok "a re-run that does not take is retried (3 tries) and the run is NOT marked healed (G47)" || no "unverified rerun marked or not retried ($(grep -c '^run rerun 72 ' "$RERUN_LOG"))"
run >/dev/null; run >/dev/null
grep -qx 72 "$SD/r.rerun-failed" && ok "after 3 cycles the failure is reported once (RERUN-FAILED) and left to a human" || no "no RERUN-FAILED record"
n=$(grep -c '^run rerun 72 ' "$RERUN_LOG"); run >/dev/null; [ "$(grep -c '^run rerun 72 ' "$RERUN_LOG")" = "$n" ] && ok "a run given up on is not retried forever" || no "kept retrying a given-up run"
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; unset REFUSE_RERUN
run >/dev/null; [ -f "$SD/r.healed-72-a1" ] && ok "a confirmed re-run is marked healed" || no "confirmed re-run not marked"
reset; on; prs; echo "5 hs5" > "$T/fixes-list.txt"; wr hs5 "$(qr 55 2026-11-17T05:14:00Z)"; REFUSE_RERUN="55"; export REFUSE_RERUN
run >/dev/null; run >/dev/null
[ ! -f "$SD/r.starved-55-a1" ] && [ "$(grep -c '^run rerun 55 ' "$RERUN_LOG")" = 6 ] && [ "$(grep -c '^run cancel 55 ' "$RERUN_LOG")" = 1 ] && ok "starve: cancelled once, then the re-run is retried on later cycles until it takes (never left cancelled)" || no "starve left a run cancelled ($(grep -c '^run cancel 55 ' "$RERUN_LOG") cancels, $(grep -c '^run rerun 55 ' "$RERUN_LOG") reruns)"
unset REFUSE_RERUN
if command -v jq >/dev/null 2>&1; then
  out="$(printf '%s' '[{"number":1,"headRefOid":"aa","labels":[{"name":"fixes-main-red"},{"name":"hold"}]},{"number":2,"headRefOid":"bb","labels":[{"name":"fixes-main-red"}]}]' | jq -r '.[]|select(all(.labels[]; .name != "hold"))|"\(.number) \(.headRefOid)"')"
  grep -qF 'select(all(.labels[]; .name != "hold"))' "$DRAIN" && [ "$out" = "2 bb" ] && ok "starve never touches a PR labelled hold (the filter the drain passes to gh keeps only #2)" || no "hold filter wrong ($out)"
fi

# ---- review fixes (2026-11-17)
# main is re-read before EVERY gate call: it turns red after the first merge of a batch, the second and third must not merge
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)" "$(pr 3 a3 green)"; AHEAD=0; export AHEAD
GATE_FLIP_MAIN="[$(mr 902 m2 completed failure)]"; export GATE_FLIP_MAIN
run >/dev/null; [ "$(calls)" = 1 ] && ok "main turns red after the first merge of a batch: the second and third are NOT gated (main re-read before each gate)" || no "gated on after main went red ($(calls) gates)"
unset GATE_FLIP_MAIN
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; GATE_FLIP_MAIN="[$(mr 902 m2 in_progress ''),$(mr 900 m000000aa completed success)]"; export GATE_FLIP_MAIN
run >/dev/null; [ "$(calls)" = 1 ] && ok "main goes pending mid-cycle: the next PR waits" || no "gated while main pending ($(calls))"
unset GATE_FLIP_MAIN
# a wrong --main-workflow name (no run of that name = unknown) merges nothing, and says so after 3 cycles in a row
reset; on; prs "$(pr 1 a1 green)"; echo '[]' > "$MAIN_RUNS"
o1="$(run)"; o2="$(run)"; [ "$(calls)" = 0 ] && ! grep -q "ALERT" < <(printf '%s\n%s\n' "$o1" "$o2") && ok "two unreadable cycles: nothing merges, no alert yet" || no "alert too early or merged"
o3="$(run)"; [ "$(calls)" = 0 ] && grep -q "ALERT: no main CI run could be read for 3 cycles" <<<"$o3" && ok "third unreadable cycle in a row: loud ALERT naming --main-workflow" || no "no ALERT after 3 unreadable cycles"
grep -q '"cycleRc":3' "$SD/r.heartbeat" && ok "the heartbeat records the unreadable cycle (rc 3)" || no "heartbeat missing"
# starve: keyed by RUN ID with a hard cap and spacing (createdAt does not move on a re-run; the old attempt-keyed marker never matched, endless loop)
reset; on; prs; echo "5 hs5" > "$T/fixes-list.txt"; wr hs5 "$(qr 55 2026-11-17T05:14:00Z)"
for i in 1 2 3 4; do run >/dev/null; done
[ "$(grep -c '^run cancel 55 ' "$RERUN_LOG")" = 1 ] && ok "starve: a re-queued run still looks old (createdAt unchanged) but is NOT cancelled again within --starve-min" || no "starve loop: $(grep -c '^run cancel 55 ' "$RERUN_LOG") cancels in 4 cycles"
reset; on; prs; echo "5 hs5" > "$T/fixes-list.txt"; wr hs5 "$(qr 55 2026-11-17T05:14:00Z)"
for i in 1 2 3 4 5; do run --starve-min 0 >/dev/null; done
[ "$(grep -c '^run cancel 55 ' "$RERUN_LOG")" = 2 ] && ok "starve: a hard cap of 2 requeues per run id even with no spacing" || no "starve cap: $(grep -c '^run cancel 55 ' "$RERUN_LOG") cancels"
# rerun_verified: a failed FIRST read of the attempt never confirms (any later read used to look like progress)
reset; on; prs "$(cpr 7 h7 CI CANCELLED)"; wr h7 "$(rr 72 CI cancelled)"; echo "completed 1" > "$T/rs-72"; REFUSE_RERUN="72"; export REFUSE_RERUN; RUNVIEW_FAIL_ATTEMPT=1; export RUNVIEW_FAIL_ATTEMPT
run >/dev/null; [ ! -f "$SD/r.healed-72-a1" ] && ok "an unreadable attempt number is a failed try, never a confirmation" || no "confirmed on a failed first read"
unset RUNVIEW_FAIL_ATTEMPT REFUSE_RERUN

# MERGE-QUEUE-1: a green merge_group run of the SAME TREE counts as main's green (upgrades pending / unverified / full only), fail closed
mgr() { printf '{"databaseId":%s,"headSha":"%s","status":"%s","conclusion":"%s"}' "$1" "$2" "$3" "$4"; }
mgq() { echo "[$1]" > "$T/mg-runs.json"; }          # merge_group runs, newest first
tree() { echo "$2" > "$T/tree-$1.txt"; }            # commit sha -> tree id
gatejob() { echo "$2" > "$T/mgjob-$1.txt"; }        # merge_group run id -> its `Merge queue gate` conclusion
pending_main() { main_runs "[$(mr 902 m2 in_progress ''),$(mr 901 m1 completed success)]"; TIP=tip0002; export TIP; }
reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0001; gatejob 700 success
run >/dev/null; [ "$(calls)" = 1 ] && ok "main pending but a green merge_group run of the SAME TREE covers it: the PR merges" || no "same-tree merge_group green ignored ($(calls))"
reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0002; gatejob 700 success
run >/dev/null; [ "$(calls)" = 0 ] && ok "a merge_group run of a DIFFERENT tree does not count (trees, not commit shas)" || no "different tree counted as green"
reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0001; gatejob 700 failure
run >/dev/null; [ "$(calls)" = 0 ] && ok "a merge_group run whose Merge queue gate job did not succeed does not count" || no "gate job failure counted"
reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success),$(mgr 699 gg0000 completed failure)"; tree gg1000 TREE0001; tree gg0000 TREE0001; gatejob 700 success
run >/dev/null; [ "$(calls)" = 0 ] && ok "ambiguity (another completed merge_group run of the same tree failed): fail closed" || no "ambiguous evidence counted"
reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 in_progress '')"; tree gg1000 TREE0001; gatejob 700 success
run >/dev/null; [ "$(calls)" = 0 ] && ok "a merge_group run still in progress is not green" || no "in-progress merge_group run counted"
reset; on; prs "$(pr 1 a1 green)"; pending_main; mgq "[]"
run >/dev/null; [ "$(calls)" = 0 ] && ok "no merge_group run at all: main stays pending" || no "pending main merged with no evidence"
for fail in TIP_FAIL TREE_FAIL MG_FAIL; do
  reset; on; prs "$(pr 1 a1 green)"; pending_main; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0001; gatejob 700 success
  env "$fail=1" bash -c 'true'; export "$fail=1"; run >/dev/null; unset "$fail"
  [ "$(calls)" = 0 ] && ok "$fail: an API error while reading the evidence fails closed" || no "$fail did not fail closed"
done
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 902 m2 completed failure),$(mr 901 m1 completed success)]"; TIP=tip0002; export TIP; tree tip0002 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0001; gatejob 700 success
run >/dev/null; [ "$(calls)" = 0 ] && ok "a RED newest main run is never overridden by merge_group evidence" || no "red main upgraded to green"
reset; on; prs "$(pr 1 a1 green)"; main_runs "[$(mr 901 m1 completed success)]"; AHEAD=9; export AHEAD; TIP=tip0009; export TIP; tree tip0009 TREE0001; mgq "$(mgr 700 gg1000 completed success)"; tree gg1000 TREE0001; gatejob 700 success
run >/dev/null; [ "$(calls)" = 1 ] && ok "more merges ahead than --max-ahead (queue batch) but the head tree is covered by a green merge_group run: merges" || no "covered batch blocked ($(calls))"
unset TIP AHEAD; AHEAD=0; export AHEAD
# freeze: only a 409 is a ghost; any other cancel failure is retried next cycle
reset; on; prs; : > "$T/fixes-branches.txt"; main_runs "[$(mr 902 m2 completed failure)]"; FLAKY_IDS="61"; export FLAKY_IDS
echo "[$(qd 61 feat-f ffff 'CI')]" > "$T/queued.json"
run --freeze >/dev/null; run --freeze >/dev/null
[ "$(cat "$RERUN_LOG" 2>/dev/null | grep -c '^run cancel 61 ')" = 0 ] && [ ! -e "$SD/r.frozen-ghost" ] && ok "freeze: a 502 cancel failure is NOT recorded as a ghost (retried each cycle)" || no "502 recorded as ghost"
unset FLAKY_IDS; run --freeze >/dev/null; [ "$(grep -c '^run cancel 61 ' "$RERUN_LOG")" = 1 ] && ok "freeze: ... and it is cancelled once the API recovers" || no "not retried after recovery"
# thaw: a run of a closed PR, or whose PR head moved, is dropped from the record, never re-run
reset; on; prs; printf 'b1,b2\n' > "$T/pr-order.txt"; printf 'b2=zzzzzzzz\n' > "$T/open-pairs.txt"; mkdir -p "$SD"
printf '%s\t%s\t%s\t%s\t%s\n' 10 b1 shaaaaa1 CI 1 >> "$SD/r.frozen"; printf '%s\t%s\t%s\t%s\t%s\n' 20 b2 shaaaaa2 CI 1 >> "$SD/r.frozen"
run --freeze --thaw-top 5 >/dev/null
[ ! -s "$RERUN_LOG" ] && [ ! -s "$SD/r.frozen" ] && ok "thaw: a closed PR's run (b1) and a moved head's run (b2) are dropped from the record, not re-run" || no "thawed a closed/moved PR ($(cat "$RERUN_LOG" 2>/dev/null | tr '\n' ' '))"

# MAIN-GREEN-NOTIFY-1: a main run whose only unfinished job is the notify job counts as completed; fail closed for everything else
nj() { # <run id> name:status:conclusion ...   (conclusion '-' = none)
  local id="$1"; shift
  python3 -I - "$id" "$@" > "$T/njobs-$id.json" <<'PY'
import json, sys
jobs = []
for a in sys.argv[2:]:
    n, st, c = a.split(":")
    jobs.append({"name": n, "status": st, "conclusion": None if c == "-" else c})
print(json.dumps({"total_count": len(jobs), "jobs": jobs}))
PY
}
NOTIFY="Notify on failure (main and nightly)"
inprog_main() { main_runs "[$(mr 902 m2 in_progress ''),$(mr 901 m1 completed success)]"; }
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "Unit Tests:completed:success" "Security Audit:completed:skipped" "$NOTIFY:queued:-"
run >/dev/null; [ "$(calls)" = 1 ] && ok "MAIN-GREEN-NOTIFY-1: only the notify job is queued, every other job succeeded/skipped: main counts as green, the PR merges" || no "queued notify-only held the merge ($(calls))"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "$NOTIFY:in_progress:-"
run >/dev/null; [ "$(calls)" = 1 ] && ok "a notify job that is already running (5 s of work) does not hold main either" || no "in-progress notify held the merge"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "Unit Tests:queued:-" "$NOTIFY:waiting:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a queued REAL job keeps main pending (notify still waiting on its needs)" || no "real queued job counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "Unit Tests:in_progress:-" "$NOTIFY:queued:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a running real job next to a queued notify job is NOT green" || no "running real job ignored"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "Unit Tests:completed:failure" "$NOTIFY:queued:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a FAILED real job is never green, notify queued or not" || no "failed real job counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "$NOTIFY:completed:failure"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a FAILED notify job still means not green" || no "failed notify counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:cancelled" "$NOTIFY:queued:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a cancelled real job is not green" || no "cancelled job counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "$NOTIFY:waiting:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a notify job still waiting on its needs does not prove the other jobs finished: not green" || no "waiting notify counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "$NOTIFY:queued:-"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a run whose job list holds only the notify job proves nothing: not green" || no "notify-only list counted as green"
reset; on; prs "$(pr 1 a1 green)"; inprog_main; nj 902 "Build:completed:success" "$NOTIFY:queued:-"; NJOBS_FAIL=1; export NJOBS_FAIL
run >/dev/null; [ "$(calls)" = 0 ] && ok "an API error reading the jobs fails closed" || no "API error counted as green"
unset NJOBS_FAIL
reset; on; prs "$(pr 1 a1 green)"; inprog_main; python3 -I -c '
import json
jobs=[{"name":"j%d"%i,"status":"completed","conclusion":"success"} for i in range(99)]+[{"name":"Notify on failure (main and nightly)","status":"queued","conclusion":None}]
print(json.dumps({"total_count":len(jobs),"jobs":jobs}))' > "$T/njobs-902.json"
run >/dev/null; [ "$(calls)" = 0 ] && ok "a 100-job (possibly truncated) list fails closed" || no "truncated job list counted as green"

reset; on; run --bogus >/dev/null 2>&1; [ $? = 2 ] && ok "unknown flag exits 2" || no "unknown flag accepted"
# ---- MERGE-NO-REFRESH-1: review = a clean CONCLUSION at head, explicit PR list, per-PR state lines ----
# never refresh a branch (pins the ruling: the drain script has no update-branch / rebase call)
drain_src="$(grep -v '^[[:space:]]*#' "$DRAIN")"
if grep -qE 'update-branch|pr (update|rebase)' <<<"$drain_src"; then no "drain refreshes branches"; else ok "drain never calls update-branch"; fi
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"
runs "$(run1 sha1 success)"; run --hold-risky >/dev/null; [ "$(calls)" = 1 ] && ok "label + review success at head: merges" || no "clean review not merged"
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"
runs "$(run1 sha1 success)" "$(run1 sha1 failure)"; run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "label present but a review run FAILED at head: held" || no "merged despite failed review"
for bad in cancelled timed_out action_required startup_failure; do
  reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"; runs "$(run1 sha1 success)" "$(run1 sha1 $bad)"
  run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "review run $bad at head: held" || no "merged with a $bad review run"
done
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"; runs; run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "label alone, no review run on record: held" || no "label alone was enough"
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"; runs "$(run1 sha1 '')"; run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "review run without a conclusion: held" || no "merged on unfinished review"
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"; runs "$(run1 oldsha success)"; run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "review success on ANOTHER sha does not count" || no "review of an old head counted"
reset; on; prs "$(pr 1 sha1 green)"; runs; run --hold-risky >/dev/null; [ "$(calls)" = 1 ] && ok "a PR that is not risky-path needs no review run" || no "non-risky PR held for a review run"
# an old PR's review run must not scroll out of a repo-wide window: 150 newer unrelated runs, the PR's own success is the 151st
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"
{ echo '['; for i in $(seq 1 150); do echo "$(run1 other$i success),"; done; run1 sha1 success; echo ']'; } > "$T/review-runs.json"
run --hold-risky >/dev/null; [ "$(calls)" = 1 ] && ok "review run found by commit even with 150 newer unrelated runs on the repo" || no "old PR held: its review run fell out of the window"
reset; on; prs "$(pr 1 sha1 green risky-path,ai-review-passed)"
{ echo '['; for i in $(seq 1 150); do echo "$(run1 other$i success),"; done; echo "$(run1 sha1 failure),"; run1 sha1 success; echo ']'; } > "$T/review-runs.json"
run --hold-risky >/dev/null; [ "$(calls)" = 0 ] && ok "a failed review run at head is still found past 150 unrelated runs: held" || no "failed review hidden by the window"
# per-PR state lines + startup line
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 red)" "$(pr 3 a3 none)" "$(pr 4 a4 pending)" "$(pr 5 a5 green '' CONFLICTING)" "$(pr 6 a6 green '' MERGEABLE draft)" "$(pr 7 a7 green hold)"; out="$(run)"
grep -q 'considering 7 PRs' <<<"$out" && grep -q 'PR #1 a1 ready' <<<"$out" && grep -q 'PR #2 a2 red' <<<"$out" && grep -q 'PR #3 a3 nochecks' <<<"$out" \
  && grep -q 'PR #4 a4 pending' <<<"$out" && grep -q 'PR #5 a5 conflict' <<<"$out" && grep -q 'PR #6 a6 draft' <<<"$out" && grep -q 'PR #7 a7 hold' <<<"$out" \
  && ok "'considering N PRs' + one state line per PR (ready/red/nochecks/pending/conflict/draft/hold)" || no "missing per-PR lines ($out)"
# explicit PR list
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; run 2 >/dev/null; [ "$(calls)" = 1 ] && grep -q '^2 a2 ' "$GATE_LOG" && ok "explicit PR list restricts the drain" || no "explicit list ignored"
reset; on; prs "$(pr 1 a1 green)"; run "1 2 3" >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] && [ "$(calls)" = 0 ] && ok "one quoted list with spaces: exit 2, nothing skipped silently" || no "quoted list accepted (rc=$rc)"
reset; on; prs "$(pr 1 a1 green)"; run "" >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] && ok "an empty PR argument (zero PRs parsed): exit 2" || no "empty PR list exited $rc"
reset; on; prs "$(pr 1 a1 green)"; run 99 >/dev/null 2>&1; rc=$?; [ "$rc" = 4 ] && ok "explicit list with none open: exit 4, not a quiet 0" || no "none-open list exited $rc"
reset; on; run abc >/dev/null 2>&1; [ $? = 2 ] && ok "non-numeric PR argument exits 2" || no "non-numeric PR accepted"
# the PR list is complete and survives errors (2026-12-02: cut to 30 of the Store's open PRs after two 504s)
reset; on; prs "$(pr 1 a1 green)"; out="$(GH_FAIL=1 run 2>&1)"; grep -q 'cannot read PRs' <<<"$out" && ok "every list attempt failing still skips the cycle (not nothing, not a stall)" || no "total list failure ($out)"
reset; on; many=(); for i in $(seq 1 70); do many+=("$(pr $i "c$i" red)"); done; many+=("$(pr 71 c71 green)"); prs "${many[@]}"
out="$(BIG_LIST_504=1 run)"; { grep -q 'considering 71 PRs' <<<"$out" && grep -q '^71 c71 ' "$GATE_LOG"; } && ok "71 open PRs, and GitHub answers 504 to a list that asks for all checks: all 71 are considered, the oldest green one is gated" || no "list cut or lost ($(head -2 <<<"$out"))"
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; echo 2 > "$T/list-fails"; out="$(run)"; [ "$(calls)" = 2 ] && ok "two failed list reads are retried, nothing is left out" || no "list retry ($out)"
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; out="$(VIEW_FAIL=1 run)"; { grep -q 'PR #1 a1 unreadable' <<<"$out" && [ "$(calls)" = 1 ] && grep -q '^2 ' "$GATE_LOG"; } && ok "a PR whose checks cannot be read is named unreadable and held; the others go on" || no "unreadable PR ($out)"
# superseded runs: the LATEST run of a check name decides, like the gate
named() { python3 -I -c 'import json,sys
p=json.loads(sys.argv[1]); p["statusCheckRollup"]=[{"name":"label check","status":"COMPLETED","conclusion":c,"startedAt":t} for c,t in (x.split("@") for x in sys.argv[2:])]; print(json.dumps(p))' "$@"; }
reset; on; prs "$(named "$(pr 1 a1 green)" FAILURE@2026-12-08T17:40:10Z SUCCESS@2026-12-08T18:06:50Z)"; run >/dev/null; [ "$(calls)" = 1 ] && ok "a check that failed and then passed on the same head is green" || no "superseded failure counted as red"
reset; on; prs "$(named "$(pr 1 a1 green)" FAILURE@2026-12-08T18:06:50Z SUCCESS@2026-12-08T17:40:10Z)"; run >/dev/null; [ "$(calls)" = 0 ] && ok "a check that passed and then failed is red (by time, not by list order)" || no "a later failure was ignored"

# ---- --reviewed-only (Ruling FALLBACK-REVIEWED-1)
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git init -q -b main "$T/checkout"; git -C "$T/checkout" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m one
# the checkout must be exactly main's tip (the gate is main's gate), so it needs an origin from the start
git init -q --bare -b main "$T/origin.git"; git -C "$T/checkout" remote add origin "$T/origin.git"; git -C "$T/checkout" push -q origin main 2>/dev/null
rrun() { run --reviewed-only; }
st() { printf '{"context":"%s","state":"%s","created_at":"%s","creator":{"login":"%s"},"description":"%s"}' "${1}" "${2}" "${3:-2026-12-08T10:00:00Z}" "${4:-voidengineer-911}" "${5-session=abc reviewed}"; }
sts() { local f="$T/status-$1.json"; shift; printf '[%s]' "$(IFS=,; echo "$*")" > "$f"; }
CR=controller/review
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; sts a1 "$(st $CR success)"
out="$(rrun)"; { [ "$(calls)" = 1 ] && grep -q '^1 a1 ' "$GATE_LOG" && grep -q 'HOLD #2 a2 waits for a review' <<<"$out"; } && ok "reviewed-only: only the PR with controller/review success on its head is gated, the other is named" || no "reviewed-only basic ($out)"
run >/dev/null; grep -q '^2 a2 ' "$GATE_LOG" && ok "without the option a PR with no status goes to the gate as before" || no "normal way changed"
held() { # <what> <status rows...>: the PR must not reach the gate
  local w="$1"; shift; reset; on; prs "$(pr 1 a1 green "${LBL:-}")"; sts a1 "$@"; out="$(rrun)"
  { [ "$(calls)" = 0 ] && grep -q 'HOLD #1' <<<"$out"; } && ok "reviewed-only holds: $w" || no "reviewed-only let through: $w ($out)"; }
held "a failed review" "$(st $CR failure)"
held "a pending review" "$(st $CR pending)"
held "success, then failure on the same head" "$(st $CR success 2026-12-08T10:00:00Z)" "$(st $CR failure 2026-12-08T11:00:00Z)"
held "success and failure in the same second" "$(st $CR success)" "$(st $CR failure)"
held "a success by an account that is not allowed" "$(st $CR success 2026-12-08T10:00:00Z 'github-actions[bot]')"
held "a review without session=" "$(st $CR success 2026-12-08T10:00:00Z voidengineer-911 'looks good')"
held "an empty session=" "$(st $CR success 2026-12-08T10:00:00Z voidengineer-911 'session= ok')"
held "a money review only" "$(st controller/money-review success)"
LBL=fixes-main-red held "a fixes-main-red PR without a review" "$(st other success)"
LBL=ai-review-passed held "the label ai-review-passed alone" "$(st other success)"
reset; on; prs "$(pr 1 a2 green)"; sts a1 "$(st $CR success)"; rrun >/dev/null; [ "$(calls)" = 0 ] && ok "a review of an older head does not count" || no "old head review merged"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; STATUS_FAIL=1 rrun >/dev/null; [ "$(calls)" = 0 ] && ok "statuses unreadable: held" || no "unreadable merged"
reset; on; prs "$(pr 1 a1 green)"; for body in 'not json' '{"message":"Server Error"}' ''; do echo "$body" > "$T/status-a1.json"; rrun >/dev/null; done; [ "$(calls)" = 0 ] && ok "a broken, error or empty statuses body: held" || no "broken body merged"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; OS_MONEY_STATUS_CREATORS="" rrun >/dev/null; [ "$(calls)" = 0 ] && ok "no allowed account configured: held" || no "empty allow-list merged"
reset; on; touch "$SD/r.reviewed-only"; prs "$(pr 1 a1 green)"; run >/dev/null; [ "$(calls)" = 0 ] && ok "the marker file makes a drain started WITHOUT the option obey the rule" || no "marker ignored"
reset; on; echo '{}' > "$T/x"; prs "$(pr 1 a1 green risky,money-review-passed)"; sts a1 "$(st $CR success)"; rrun >/dev/null; [ "$(calls)" = 0 ] && ok "a money PR still needs the money review as well" || no "money review dropped"
sts a1 "$(st $CR success)" "$(st controller/money-review success)"; rrun >/dev/null; [ "$(calls)" = 1 ] && ok "a money PR with both reviews is gated" || no "money PR with both held"
# the AI review of a risky-path PR: a commit status on the head counts (the Store's review runs carry main's sha)
reset; on; runs; prs "$(pr 1 a1 green risky-path,ai-review-passed)"; sts a1 "$(st $CR success)"; rrun >/dev/null; [ "$(calls)" = 0 ] && ok "risky-path without an AI review at the head is held" || no "risky-path merged without AI review"
sts a1 "$(st $CR success)" "$(st 'AI review' success 2026-12-08T10:00:00Z 'github-actions[bot]' clean)"; rrun >/dev/null; [ "$(calls)" = 1 ] && ok "the AI review commit status on the head counts when no run carries the head sha" || no "AI review status not accepted"

# the merge step reads the review once more
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; GATE_EVAL=1 rrun >/dev/null; grep -q -- '^pr merge 1 .*--squash --delete-branch --match-head-commit a1' "$T/merge.log" 2>/dev/null && ok "no merge queue: the last step is the pinned squash merge" || no "merge step ($(cat "$T/merge.log" 2>/dev/null))"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; out="$(GATE_EVAL=1 GATE_FLIP_STATUS="[$(st $CR failure 2026-12-08T12:00:00Z)]" rrun)"
{ [ ! -f "$T/merge.log" ] && grep -q 'no valid review on a1 just before the merge (rejected)' <<<"$out"; } && ok "a 'no' posted while the gate polls stops the merge" || no "late rejection merged ($out)"
# the last look: everything below changes WHILE the gate polls (the gate stub makes the change, then runs the merge step); nothing may merge
pj() { python3 -I -c 'import json,sys;p=json.loads(sys.argv[1]);p[sys.argv[2]]=json.loads(sys.argv[3]);print(json.dumps(p))' "$@"; }
late() { # <what> <text the refusal must name> <env assignments for the run>
  reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; out="$(eval "$3 GATE_EVAL=1 rrun")"
  { [ ! -f "$T/merge.log" ] && grep -q "REFUSED PR 1: .*$2" <<<"$out"; } && ok "the last look refuses: $1" || no "merged although: $1 ($out)"; }
late "hold put on the PR while the gate polls" "on hold" "GATE_FLIP_PRS='[$(pr 1 a1 green hold)]'"
late "the PR turned into a draft" "a draft" "GATE_FLIP_PRS='[$(pr 1 a1 green "" MERGEABLE draft)]'"
late "the PR was moved to another base" "no longer goes into main" "GATE_FLIP_PRS='[$(pj "$(pr 1 a1 green)" baseRefName '"dev"')]'"
late "the PR was closed" "not open" "GATE_FLIP_PRS='[$(pj "$(pr 1 a1 green)" state '"CLOSED"')]'"
late "the head moved on" "head moved" "GATE_FLIP_PRS='[$(pr 1 a9 green)]'"
late "the stop file of the loop appeared" "stop file" "GATE_TOUCH='$SD/r.stop'"
late "the global stop file appeared" "global stop file" "GATE_TOUCH='$HOME/.claude/handoff/drain.stop'"
late "the loop was switched off (enabled file removed)" "switched off" "GATE_RM='$SD/r.enabled'"
late "the PR could not be read (API error)" "could not be read" "PREMERGE_FAIL=1"
late "the PR answer is an empty object" "could not be read" "PREMERGE_BODY='{}'"
late "the PR answer is not JSON" "could not be read" "PREMERGE_BODY='not json'"
late "the PR answer is empty" "could not be read" "PREMERGE_BODY=''"
late "the PR answer lacks its labels" "incomplete" "PREMERGE_BODY='{\"state\":\"OPEN\",\"isDraft\":false,\"baseRefName\":\"main\",\"headRefOid\":\"a1\"}'"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; GATE_EVAL=1 rrun >/dev/null
{ grep -q -- '^pr merge 1 .*--match-head-commit a1' "$T/merge.log" 2>/dev/null && grep -q -- '^handover 1 a1 --repo .* --polls 1 --interval 0 --max-wait-min 0$' "$T/handover.log"; } && ok "nothing changed: the repo's own gate is run once more (one poll, no replacement merge command) and does the pinned merge" || no "hand-over ($(cat "$T/handover.log" "$T/merge.log" 2>&1))"
RM="$ROOT/os/ops/lib/reviewed-merge.sh"; rm -f "$T/merge.log"
REVIEWED_MERGE_ACTIVE=1 DRAIN_NAME=r DRAIN_STATE_DIR="$SD" DRAIN_GLOBAL_STOP="$HOME/.claude/handoff/drain.stop" bash "$RM" o/r 1 a1 voidengineer-911 "$T/checkout" "$T/gate.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" = 1 ] && [ ! -f "$T/merge.log" ]; } && ok "the hand-over cannot call itself again" || no "re-entry allowed (rc $rc)"
env -u DRAIN_GLOBAL_STOP GATE_EVAL=1 DRAIN_NAME=r DRAIN_STATE_DIR="$SD" bash "$RM" o/r 1 a1 voidengineer-911 "$T/checkout" "$T/gate.sh" >/dev/null 2>&1; rc=$?
{ [ "$rc" = 1 ] && [ ! -f "$T/merge.log" ]; } && ok "stop files not known (called outside the drain): refuses" || no "unknown stop files merged (rc $rc)"
# a stop file or a switch-off that comes during a cycle: the next PR's gate is never started
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; sts a1 "$(st $CR success)"; sts a2 "$(st $CR success)"; out="$(GATE_TOUCH="$SD/r.stop" rrun)"
{ [ "$(calls)" = 1 ] && grep -q 'stopped or switched off during the cycle' <<<"$out"; } && ok "a stop file written while a gate runs: no second gate in that cycle" || no "second gate started after the stop file ($(cat "$GATE_LOG"))"
reset; on; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)"; sts a1 "$(st $CR success)"; sts a2 "$(st $CR success)"; GATE_RM="$SD/r.enabled" rrun >/dev/null
[ "$(calls)" = 1 ] && ok "the switch removed while a gate runs: no second gate in that cycle" || no "second gate after the switch was removed"

# merge queue
queue() { printf '{"data":{"repository":{"mergeQueue":{"entries":{"nodes":[%s]}}}}}' "$1" > "$T/queue.json"; }
qe() { printf '{"pullRequest":{"number":%s,"headRefOid":"%s"}}' "$1" "$2"; }
age_q() { echo "$1 1000" > "$SD/r.queued.1.a1"; }   # queued $1 times, long ago
mkdir -p "$T/checkout/scripts/ci"; printf '#!/bin/bash\necho "enqueue $*" >> "%s/merge.log"\n' "$T" > "$T/checkout/scripts/ci/merge-queue-enqueue.sh"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; queue ""; out="$(GATE_EVAL=1 rrun)"
{ grep -q '^enqueue .* 1 a1$' "$T/merge.log" && grep -q 'QUEUED #1 a1 (time 1 of 3)' <<<"$out" && ! grep -q MERGED <<<"$out"; } && ok "with a merge queue the repo's enqueue script is used and the log says queued, not merged" || no "enqueue ($out)"
queue "$(qe 1 a1)"; age_q 1; : > "$GATE_LOG"; rrun >/dev/null; [ "$(calls)" = 0 ] && ok "a PR that is in the queue is left alone" || no "queued PR gated again"
queue ""; echo "1 $(date +%s)" > "$SD/r.queued.1.a1"; rrun >/dev/null; [ "$(calls)" = 0 ] && ok "just fallen out of the queue: not queued again at once" || no "requeued at once"
age_q 1; rrun >/dev/null; { [ "$(calls)" = 1 ] && [ "$(cut -d' ' -f1 "$SD/r.queued.1.a1")" = 2 ]; } && ok "fallen out 10 minutes ago: queued again, counted" || no "no retry"
age_q 3; : > "$GATE_LOG"; out="$(rrun)"; { [ "$(calls)" = 0 ] && grep -q 'HOLD #1 a1 queued 3 times on this head: given up' <<<"$out"; } && ok "queued 3 times on one head: given up and named, no endless loop" || no "no cap ($out)"
prs "$(pr 1 a2 green)"; sts a2 "$(st $CR success)"; rrun >/dev/null; [ "$(calls)" = 1 ] && ok "a new reviewed head starts a new count" || no "cap sticks to the PR"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; QUEUE_FAIL=1 rrun >/dev/null; [ "$(calls)" = 0 ] && ok "an unreadable queue is not an empty one: nothing is gated" || no "gated with an unreadable queue"
reset; on; prs "$(pr 1 a1 green)"; queue "$(qe 1 a1)"; out="$(rrun)"; grep -q 'WARNING #1 is in the merge queue without a valid review (none)' <<<"$out" && ok "a PR queued earlier without a review is named" || no "unreviewed queue entry silent ($out)"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; queue "$(qe 7 b7),$(qe 8 b8),$(qe 9 b9)"; out="$(rrun)"; { [ "$(calls)" = 0 ] && grep -q 'batch full' <<<"$out"; } && ok "PRs already in the queue count toward the batch" || no "queue not counted"
rm -f "$T/queue.json"

# red main, network, checkout
reset; on; main_runs "[$(mr 901 m1 completed failure)]"; prs "$(pr 1 a1 green)" "$(pr 2 a2 green fixes-main-red)" "$(pr 3 a3 green fixes-main-red)"; sts a1 "$(st $CR success)"; sts a2 "$(st $CR success)"
rrun >/dev/null; { [ "$(calls)" = 1 ] && grep -q '^2 ' "$GATE_LOG"; } && ok "red main: only the REVIEWED fixes-main-red PR is gated" || no "red main ($(cat "$GATE_LOG"))"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; t0=$SECONDS; out="$(GH_HANG=1 DRAIN_GH_TIMEOUT=1 rrun)"; { [ $((SECONDS - t0)) -lt 25 ] && grep -q 'cannot read PRs' <<<"$out"; } && ok "a gh call that hangs is cut off and the cycle ends" || no "hang not cut ($((SECONDS - t0)) s)"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; touch "$T/net-down"
bash "$DRAIN" --repo "$REPO_SLUG" --dir "$T/checkout" --gate "$T/gate.sh" --name r --interval 1 --reviewed-only > "$T/loop.log" 2>&1 & lp=$!
for i in $(seq 1 30); do grep -q 'cannot read PRs' "$T/loop.log" && break; sleep 0.5; done; rm -f "$T/net-down"
for i in $(seq 1 40); do [ -s "$GATE_LOG" ] && break; sleep 0.5; done
{ grep -q 'cannot read PRs' "$T/loop.log" && [ "$(calls)" -ge 1 ]; } && ok "the SAME loop goes on after the network was gone" || no "loop did not survive ($(tail -3 "$T/loop.log"))"
touch "$SD/r.stop"; wait "$lp"
git clone -q "$T/origin.git" "$T/other" 2>/dev/null; git -C "$T/other" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m two; git -C "$T/other" push -q origin main 2>/dev/null
reset; on; prs "$(pr 1 a1 red)"; rrun >/dev/null; [ "$(git -C "$T/checkout" log -1 --format=%s)" = two ] && ok "the checkout (the gate's own code) is fast-forwarded to main" || no "checkout not refreshed"
git -C "$T/checkout" checkout -q -b side; reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; out="$(rrun)"; { [ "$(calls)" = 0 ] && grep -q 'is not on main' <<<"$out"; } && ok "a checkout that is not on main merges nothing (its gate is not main's)" || no "side branch gate used"
git -C "$T/checkout" checkout -q main
# a gate older than main's, or one with local commits on top, merges nothing: the checkout must be exactly origin/main after the refresh
git -C "$T/checkout" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m local
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; out="$(rrun)"
{ [ "$(calls)" = 0 ] && grep -q 'gate not refreshed' <<<"$out"; } && ok "a checkout with a local commit on top of main merges nothing and says: gate not refreshed" || no "ahead checkout merged ($out)"
git -C "$T/checkout" reset -q --hard origin/main
git -C "$T/checkout" remote set-url origin "$T/nowhere.git"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; out="$(rrun)"
{ [ "$(calls)" = 0 ] && grep -q 'gate not refreshed' <<<"$out"; } && ok "main cannot be fetched (GitHub or network down): the old gate is not trusted, nothing merges" || no "stale gate merged ($out)"
git -C "$T/checkout" remote set-url origin "$T/origin.git"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; rrun >/dev/null; [ "$(calls)" = 1 ] && ok "control: the checkout at main's tip merges again" || no "control after the checkout cases"
# blind: GitHub or the checkout unreadable for DRAIN_BLIND_MIN minutes raises ONE finding through the same brain path as the stall finding
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; touch "$T/net-down"; DRAIN_BLIND_MIN=0 rrun >/dev/null
{ grep -q '"kind": "drain-blind"' "$POST_LOG" && grep -q 'GitHub cannot be read' "$POST_LOG"; } && ok "GitHub unreadable for the limit: a drain-blind finding is posted" || no "no blind finding ($(head -c 300 "$POST_LOG"))"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; touch "$T/net-down"; rrun >/dev/null
! grep -q 'drain-blind' "$POST_LOG" 2>/dev/null && ok "one unreadable cycle (under the limit) raises no alert" || no "alert after one cycle"
reset; on; prs "$(pr 1 a1 green)"; sts a1 "$(st $CR success)"; git -C "$T/checkout" remote set-url origin "$T/nowhere.git"; DRAIN_BLIND_MIN=0 rrun >/dev/null
{ grep -q '"kind": "drain-blind"' "$POST_LOG" && grep -q 'gate not refreshed' "$POST_LOG"; } && ok "a checkout that cannot be updated for the limit: a drain-blind finding names it" || no "no blind finding for the checkout ($(head -c 300 "$POST_LOG"))"
git -C "$T/checkout" remote set-url origin "$T/origin.git"
reset; on; prs "$(pr 1 a1 green)"; queue "$(qe 1 a1)"; out="$(run --report --reviewed-only)"
{ grep -q 'may still merge' <<<"$out" && ! grep -q 'Nothing can merge now' <<<"$out"; } && ok "a queued PR without a review: the status does not say 'nothing can merge'" || no "queued unreviewed PR hidden ($out)"
rm -f "$T/queue.json"

# report: read only, off or on, plain words
reset; prs "$(pr 1 a1 green)" "$(pr 2 a2 green)" "$(pr 3 a3 red)" "$(pr 4 a4 green '' CONFLICTING)" "$(pr 5 a5 green '' MERGEABLE draft)" "$(pr 6 a6 green)" "$(pr 7 a7 green '' UNKNOWN)"
sts a1 "$(st $CR success)"; sts a6 "$(st $CR failure)"; main_runs "[$(mr 900 m000000aa completed cancelled)]"; rm -rf "$SD"
out="$(run --report)"
{ grep -q '^r: 7 open PRs' <<<"$out" && grep -q '1 ready to merge: #1;' <<<"$out" && grep -q '1 waits for a review: #2;' <<<"$out" && grep -q '1 review said no: #6;' <<<"$out" && grep -q '1 red (a check failed): #3' <<<"$out" && grep -q '1 in conflict' <<<"$out" && grep -q '1 draft' <<<"$out"; } && ok "--report says in plain words what is ready and why the rest waits" || no "report words ($out)"
{ [ "$(grep -vc -- '--dry-run' "$GATE_LOG")" = 0 ] && [ "$(calls)" = 1 ] && [ ! -s "$RERUN_LOG" ] && [ ! -s "$POST_LOG" ] && [ ! -d "$SD" ] && [ ! -f "$T/merge.log" ]; } && ok "--report works while the drain is off and changes nothing (gate only with --dry-run, no re-run, no post, no state)" || no "report had side effects ($(cat "$GATE_LOG" "$RERUN_LOG"; ls "$SD"))"
out="$(GATE_RC=1 run --report-full)"; { grep -q '1 refused by the merge gate: #1' <<<"$out" && grep -q 'Nothing can merge now' <<<"$out" && grep -q '#2 review: no review of this version (a2)' <<<"$out"; } && ok "a gate refusal shows in the report; with nothing ready it says so" || no "report gate refusal ($out)"
out="$(GH_FAIL=1 run --report)"; grep -q 'not known what can merge' <<<"$out" && ok "GitHub unreadable: the report says not known, never 0" || no "unreadable report ($out)"
reset; on; prs "$(pr 1 a1 green)"; rrun >/dev/null; grep -q "^review	1	" "$SD/r.report" && ok "the loop leaves the same report for /fallback status" || no "no loop report"
echo "drain: $p passed, $f failed"; [ "$f" = 0 ]
