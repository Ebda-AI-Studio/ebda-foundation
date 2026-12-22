#!/usr/bin/env bash
# Ebda AI OS - drain.sh: the durable merge loop for ONE repo (replaces the controller's drain2.sh / drain-fdn.sh).
#
#   drain.sh --repo OWNER/NAME --dir CHECKOUT [--gate PATH] [--hold-risky] [--name N] [--interval S]
#            [--stall-min 60] [--held-min 120] [--max-wait-min 20] [--main-workflow CI|none] [--review-workflow "AI review"] [--max-ahead 3] [--starve-min 20] [--freeze] [--thaw-top 10] [--max-builders 2] [--once]
#            --max-builders N (default OS_MAX_BUILDERS=2; a limit on CI re-runs, not on builder agents): at most N PRs are healed (cancelled runs re-run) per cycle.
#
# Every cycle: list open PRs into main that are green and mergeable, and merge each through the merge gate (head pinned, three
# consecutive polls, explicit required checks: never `gh pr merge` directly). With --hold-risky a PR labelled `risky-path` (set by
# the ai-review workflow) waits until it also carries `ai-review-passed`.
#   --gate     the merge-gate script, absolute or relative to --dir (default: $HOME/.claude/scripts/merge-gate.sh). It runs as
#              `<gate> <pr> <sha> --repo R --interval 30 --max-wait-min M`. DRAIN_REQUIRED_JSON, when set, becomes MERGE_GATE_REQUIRED_JSON.
#   --once     one cycle, then exit (tests, manual runs).
#   --main-workflow  the repo's push-CI workflow on main (default CI; `none` turns the main checks off). MAIN GATE (G74 / DRAIN-5): nothing
#              merges unless the newest completed main run is a success and no main run is queued/in progress at that moment, and at most
#              --max-ahead (default 3, DRAIN-BATCH-1) merges sit on top of the last green main commit (so up to 3 PRs may merge in a row; main is
#              re-read before EVERY gate call, and a main that turned red/pending mid-cycle stops the cycle). If the merge's own push run is not
#              registered yet the previous green run is the newest: bounded by --max-ahead. Unreadable = not green (fail closed). A PR
#              labelled `fixes-main-red` may merge while main is red (one per cycle) so the fix for a red main is never deadlocked. A main
#              run that ended CANCELLED on the newest commit is re-run once per run id+attempt (every main commit gets a full run).
#   HEAL (G47, DRAIN-HEAL-6/7): a PR whose only red is a CANCELLED/TIMED_OUT run (main-first preemption, hung job) gets that workflow's
#              run re-run once per run id+attempt (cap 20), for ANY workflow incl. "Deploy change label" - never only the required ones -
#              but ONLY while main is green with batch room and no main run is queued/in progress (a heal then is a cancel/re-run loop
#              that starves main CI), and at most (max-ahead - ahead) PRs per cycle, oldest first (DRAIN-HEAL-4).
#   STARVE (DRAIN-STARVE-1): runners take the NEWEST queued job first, so a required check on a `fixes-main-red` PR head can sit queued for
#              hours (#884, 2h20m). Any run on a fixes-main-red PR's current head queued > --starve-min (default 20) is cancelled and re-run
#              (back of the queue, picked next), at most 2 times per RUN ID and --starve-min apart (createdAt does not move on a re-run). Only current
#              fixes-main-red heads are touched, never one labelled `hold` (old ghost runs 409). Every re-run is read back and confirmed (RERUN-VERIFIED-1).
#   FREEZE (--freeze, Ruling MAIN-RED-FREEZE-1): while main CI is RED, every QUEUED run that is not on main and not a fixes-main-red PR head is
#              cancelled (they compete for the runners that main's fix needs; 101 queued runs once starved #884 for 3 h) and recorded in
#              <name>.frozen; a run whose cancel is refused (409, a ghost that holds no runner) is remembered and never retried. When main turns
#              green the --thaw-top (default 10) oldest PRs' frozen runs are re-run, AI review first, a batch per cycle; the rest follow.
#   MONEY (G49, MONEY-SHA-1): a `risky` PR needs the label money-review-passed AND the commit status `controller/money-review` = success on its
#              exact head sha (set by the controller after the independent review: `gh api repos/<repo>/statuses/<sha> -f state=success
#              -f context=controller/money-review`) by an account in OS_MONEY_STATUS_CREATORS (os.env, default the personal owner; empty = refuse all). A new head has no status,
#              so a PASS covers one head; a fetch error, an empty or non-list answer, or a status by any other creator refuses.
# Safety:
#   - OFF until switched over: does nothing unless $OS_STATE_DIR/drain/<name>.enabled exists (so installing the launchd job never
#     races a controller's own loop). Turn on: touch it. Turn off: rm it, or touch <name>.stop. A global ~/.claude/handoff/drain.stop
#     also stops it (same file the controller loops honour).
#   - one instance per repo (lock drain-<name>) and one gate per PR (lock drain-<name>-pr<N>, plus a gate-process check): launchd
#     restarts it every 5 minutes, a second copy exits at once.
#   - a PR whose gate failed is not retried on the same head for 10 minutes.
# Heartbeat + stall: every cycle writes $OS_STATE_DIR/drain/<name>.heartbeat and the os-state status; every 10 minutes it POSTs a
# findings snapshot (source drain-<name>) to the brain. Progress = a merge, or nothing waiting. Eligible PRs waiting with no progress for
# --stall-min opens ONE finding `drain-stall` (P1; the brain alerts once per finding and resolves it when the next snapshot omits it);
# risky PRs held longer than --held-min open `drain-held` (digest). Brain unreachable: the finding stays visible in the heartbeat file.
#   PR_NUMBER  optional, repeatable: restrict the drain to these PRs (one whole number per argument). A single argument holding whitespace
#              ("12 13 14" quoted) is exit 2: a loop once received its list as ONE quoted string, skipped everything and exited 0. A malformed or
#              empty argument is exit 2; an explicit list none of which is open on the first cycle is exit 4. Never a quiet 0.
#   --review-workflow  name of the AI-review workflow (default "AI review"). With --hold-risky a risky-path PR needs the label AND this workflow at its
#              HEAD sha: >=1 success, no failure/cancelled/timed_out/action_required/startup_failure run, none still running. A label alone, or a run that
#              is merely `completed` (a FAILED review is completed too), is not review (Ruling MERGE-NO-REFRESH-1).
# Never refreshes a branch: the drain does not call update-branch or rebase (Ruling MERGE-NO-REFRESH-1; the org ruleset never required up-to-date, and a
# refresh restarts CI + review on every PR). Main's push CI is the integration check (the MAIN GATE above).
# Every cycle logs `considering N PRs` and one `PR #n <sha> <state>` line per PR considered (state: ready | draft | hold | conflict | unknown | unreadable | nochecks | pending | red | rejected).
#   --reviewed-only  (Ruling FALLBACK-REVIEWED-1; what fallback.sh uses, implies --hold-risky; also on when $OS_STATE_DIR/drain/<name>.reviewed-only exists,
#              whoever starts the loop) EVERY PR, whatever it touches, needs the commit status `controller/review` = success on its EXACT head, by an account in
#              OS_MONEY_STATUS_CREATORS, with `session=<id>`. Missing, failed, unreadable = held and named. Read again in the merge step itself
#              (lib/reviewed-merge.sh): stop files, the switch, and the PR (open, not draft, base, head, `hold`, review labels), then the review, then the
#              repo's own gate once more does the merge. A checkout that is not exactly main's tip merges nothing; GitHub, the queue or the checkout
#              unreadable for DRAIN_BLIND_MIN (30) minutes opens one `drain-blind` finding. The AI review of a risky-path PR may be the `AI review` commit status on the head: the Store's review runs on
#              workflow_run, so its runs carry main's sha and no run is ever found by the PR head. Merge queue: a queued PR is left alone; one that fell
#              out is queued again after 10 min, at most 3 times per head (DRAIN_QUEUE_CAP), then named. The checkout must be on main, and is fast-forwarded.
#              Every gh call is cut off after DRAIN_GH_TIMEOUT s (120), so a dead connection cannot freeze the loop.
#   --report | --report-full   read only: print which PRs would merge and why the others wait, then exit. Needs no enabled file, takes no lock, writes no state,
#              re-runs, cancels, posts and merges nothing (a ready PR goes through the gate with --dry-run).
# Exit: 0 normally / when off or stopped, 2 usage (incl. a malformed PR list), 4 explicit PR list with none open.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/args.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/args.sh" || exit 2
args_help "${BASH_SOURCE[0]}" "$@"
REPO=""; DIR=""; GATE="$HOME/.claude/scripts/merge-gate.sh"; HOLD=0; NAME=""; INTERVAL=60; STALL_MIN=60; HELD_MIN=120; MAXWAIT=20; ONCE=0; MAIN_WF="CI"; REVIEW_WF="AI review"; PRLIST=(); EXPLICIT=0; FIRST_CYCLE=1; MAX_AHEAD=3; STARVE_MIN=20; STARVE_CAP=2; FREEZE=0; THAW_TOP=10; MAX_BUILDERS=""; REVIEWED=0; REPORT=0; HAS_QUEUE=0; QUEUE=""; QUEUE_CAP="${DRAIN_QUEUE_CAP:-3}"
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:?}"; shift ;; --dir) DIR="${2:?}"; shift ;; --gate) GATE="${2:?}"; shift ;; --hold-risky) HOLD=1 ;;
    --name) NAME="${2:?}"; shift ;; --interval) INTERVAL="${2:?}"; shift ;; --stall-min) STALL_MIN="${2:?}"; shift ;;
    --held-min) HELD_MIN="${2:?}"; shift ;; --max-wait-min) MAXWAIT="${2:?}"; shift ;; --once) ONCE=1 ;;
    --main-workflow) MAIN_WF="${2:?}"; shift ;; --review-workflow) REVIEW_WF="${2:?}"; shift ;; --max-ahead) MAX_AHEAD="${2:?}"; shift ;; --starve-min) STARVE_MIN="${2:?}"; shift ;; --freeze) FREEZE=1 ;; --reviewed-only) REVIEWED=1 ;; --report) REPORT=1 ;; --report-full) REPORT=2 ;; --thaw-top) THAW_TOP="${2:?}"; shift ;; --max-builders) MAX_BUILDERS="${2:?}"; shift ;;
    -*) args_unknown "${BASH_SOURCE[0]}" "$1" ;;
    *) EXPLICIT=1
       case "$1" in
         *[[:space:]]*) echo "drain: one argument contains whitespace ('$1'): pass each PR number as its own argument (a list quoted as one string was skipped whole once)" >&2; exit 2 ;;
         ''|*[!0-9]*) echo "drain: PR arguments must be one whole number each, got '$1'" >&2; exit 2 ;;
       esac
       PRLIST+=("$1") ;;
  esac
  shift
done
[ -n "$REPO" ] && [ -n "$DIR" ] || { echo "drain: --repo and --dir are required (try --help)" >&2; exit 2; }
case "$REPO" in */*) ;; *) echo "drain: --repo must be OWNER/NAME" >&2; exit 2 ;; esac
whole() { case "$2" in ''|*[!0-9]*) echo "drain: $1 must be a whole number" >&2; exit 2 ;; esac; }
whole --interval "$INTERVAL"; whole --stall-min "$STALL_MIN"; whole --held-min "$HELD_MIN"; whole --max-wait-min "$MAXWAIT"; whole --max-ahead "$MAX_AHEAD"; whole --starve-min "$STARVE_MIN"; whole --thaw-top "$THAW_TOP"
[ -n "$NAME" ] || NAME="${REPO##*/}"
case "$NAME" in *[!A-Za-z0-9._-]*|'') echo "drain: --name must be [A-Za-z0-9._-]" >&2; exit 2 ;; esac
[ -d "$DIR" ] || { echo "drain: --dir $DIR does not exist" >&2; exit 2; }
case "$GATE" in /*) ;; *) GATE="$DIR/$GATE" ;; esac
[ -n "${DRAIN_REQUIRED_JSON:-}" ] && export MERGE_GATE_REQUIRED_JSON="$DRAIN_REQUIRED_JSON"

# shellcheck source=lib/os-config.sh
. "$HERE/lib/os-config.sh" 2>/dev/null && os_config_load 2>/dev/null || true
: "${MAX_BUILDERS:=${OS_MAX_BUILDERS:-2}}"; case "$MAX_BUILDERS" in ''|*[!0-9]*) echo "drain: --max-builders must be a whole number" >&2; exit 2 ;; esac
# shellcheck source=lib/single-instance.sh
. "$HERE/lib/single-instance.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/single-instance.sh" || exit 2
# shellcheck source=lib/brain-post.sh
. "$HERE/lib/brain-post.sh" 2>/dev/null || true
. "$HERE/lib/os-state.sh" 2>/dev/null || true
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

SD="${OS_STATE_DIR:-$HOME/.whisky-os-state}/drain"; [ "$REPORT" != 0 ] || mkdir -p "$SD"
[ -f "$SD/$NAME.reviewed-only" ] && REVIEWED=1
[ "$REVIEWED" = 1 ] && HOLD=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE   # a git hook's environment would point `git -C "$DIR"` at another repo
# Go ignores SIGALRM, so a small parent kills gh when it hangs. Exported: the gate and its merge step are bash and use the same limit.
if command -v perl >/dev/null 2>&1; then
  gh() { perl -e 'my $t=shift; my $p=fork; if(!$p){exec @ARGV; exit 127} $SIG{ALRM}=sub{kill "KILL",$p; waitpid $p,0; exit 124}; alarm $t; waitpid $p,0; exit(($? & 127) ? 128+($? & 127) : $?>>8)' "${DRAIN_GH_TIMEOUT:-120}" gh "$@"; }
  if [ "$REVIEWED" = 1 ] || [ "$REPORT" != 0 ]; then export -f gh; fi
fi
ENABLED="$SD/$NAME.enabled"; STOP="$SD/$NAME.stop"; GLOBAL_STOP="$HOME/.claude/handoff/drain.stop"
HB="$SD/$NAME.heartbeat"; PROG="$SD/$NAME.progress"; POSTED="$SD/$NAME.last-post"
log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
halted() { [ -f "$STOP" ] || [ -f "$GLOBAL_STOP" ]; }
if [ "$REPORT" = 0 ]; then
# Off by design until switched over (F-DRAIN-1): launchd fires this every 5 min, so say it once a day, not 288 times.
if [ ! -f "$ENABLED" ]; then
  IDLE_MARK="$SD/$NAME.idle-logged"
  if [ -z "$(find "$IDLE_MARK" -mmin -1440 2>/dev/null)" ]; then
    log "drain $NAME: not switched over ($ENABLED absent); idle (logged once per 24h)"; : > "$IDLE_MARK"
  fi
  exit 0
fi
halted && { log "drain $NAME: stop file present; idle"; exit 0; }
single_instance "drain-$NAME"
fi
TMPD="$(mktemp -d)"; NOTES="$TMPD/notes"; : > "$NOTES"
trap 'rm -rf "$TMPD"; si_release "drain-$NAME"' EXIT   # replaces single_instance's own trap (si_release frees only a lock this shell owns)
note() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}" >> "$NOTES"; }   # <code> <pr> [why]: the report; the last line of a PR wins

epoch() { date +%s; }
read_int() { local v; v="$(cat "$1" 2>/dev/null || true)"; case "$v" in ''|*[!0-9]*) echo 0 ;; *) echo "$v" ;; esac; }

# The open PRs into main as GitHub JSON; exit 3 when GitHub cannot be read (unknown is not "nothing").
# Two steps: every PR WITHOUT its checks, then the checks of each mergeable PR on its own. Asking for all checks in one call made GitHub answer 504 on
# ebda-store, and the old way out (30, then 15 PRs) silently left the older ones out (2026-12-02). A PR whose checks cannot be read stays in the list
# as `unreadable`. DRAIN_LIST_BACKOFF is the space-separated sleeps between attempts (tests: "0 0 0").
LIST_MAX=1000
list_raw() {
  local out="" got=0 sl n d="$TMPD/views"; rm -rf "$d"; mkdir -p "$d"
  for sl in ${DRAIN_LIST_BACKOFF:-3 8 15} end; do
    out="$(gh pr list --repo "$REPO" --state open --base main --limit "$LIST_MAX" --json number,mergeable,isDraft,labels,headRefOid 2>/dev/null)" && { got=1; break; }
    [ "$sl" = end ] || sleep "$sl"
  done
  [ "$got" = 1 ] || return 3
  for n in $(printf '%s' "$out" | python3 -I -c 'import json,sys
d=json.load(sys.stdin)
if len(d) >= int(sys.argv[1]): print("drain: %d open PRs read, the limit: there may be more" % len(d), file=sys.stderr)
print(*[p["number"] for p in d if p.get("mergeable") == "MERGEABLE" and not p.get("isDraft") and "hold" not in [l.get("name") for l in p.get("labels") or []]])' "$LIST_MAX"); do
    gh pr view "$n" --repo "$REPO" --json headRefOid,statusCheckRollup > "$d/$n.json" 2>/dev/null || gh pr view "$n" --repo "$REPO" --json headRefOid,statusCheckRollup > "$d/$n.json" 2>/dev/null || rm -f "$d/$n.json"
  done
  printf '%s' "$out" | python3 -I "$HERE/lib/drain_eligible.py" --mode join --dir "$d" 2>/dev/null || return 3
}
# --only N,N,... restricts to an explicit PR list (empty = every open PR)
ONLY_ARGS=(); [ "${#PRLIST[@]}" -gt 0 ] && ONLY_ARGS=(--only "$(IFS=,; echo "${PRLIST[*]}")")
# stdin: list_raw output. prints "<pr> <sha> <risky 0|1> <passed 0|1> ..." per green+mergeable PR
# (eligibility lives in ONE place (lib/drain_eligible.py), shared with loop-watchdog's stall count (G15))
list_ready() { python3 -I "$HERE/lib/drain_eligible.py" --mode drain ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} 2>/dev/null || return 3; }
# stdin: list_raw output. prints "<pr> <sha> <state>" for EVERY considered PR (why a PR is or is not ready)
list_states() { python3 -I "$HERE/lib/drain_eligible.py" --mode states ${ONLY_ARGS[@]+"${ONLY_ARGS[@]}"} 2>/dev/null || return 3; }

# review at HEAD by conclusion: >=1 success, none failed/cancelled/timed_out/action_required/startup_failure, none unfinished
review_ok() { # $1 = head sha
  # BY COMMIT, never repo-wide: a repo-wide `--limit 100` window lets an older PR's review run scroll out (a busy repo) and holds that PR forever
  gh run list --repo "$REPO" --workflow "$REVIEW_WF" --commit "$1" --limit 100 --json conclusion,headSha 2>/dev/null | python3 -I -c '
import json, sys
sha = sys.argv[1]
c = [(r.get("conclusion") or "").lower() for r in json.load(sys.stdin) if r.get("headSha") == sha]
bad = {"failure", "cancelled", "timed_out", "action_required", "startup_failure", ""}
sys.exit(0 if "success" in c and not any(x in bad for x in c) else 1)
' "$1" 2>/dev/null
}

# PR numbers repeat across repos: match this repo too, or a gate on another repo's #N would skip ours
gate_running() { pgrep -f "merge-gate.sh $1 .*--repo $REPO " >/dev/null 2>&1; }

# Re-run a run and VERIFY it took (2026-11-17: a cancel + re-run left #811's CI and a main CI run cancelled for good, because the re-run was
# asked for while the run was still cancelling, failed silently, and the once-per-run marker stopped any retry). Waits for the run to be
# `completed` (a run that is still cancelling cannot be re-run), re-runs, then reads the run back: it must be queued / in progress or on a
# higher attempt. Up to 3 tries. Returns 0 only when the re-run is confirmed; 1 = still dead, the caller must NOT mark it done.
rerun_verified() { # $1 = run id, rest = extra `gh run rerun` args (e.g. --failed)
  local id="$1" i w st st2 att0 att2; shift
  att0="$(gh run view "$id" --repo "$REPO" --json attempt --jq .attempt 2>/dev/null)" || att0=""
  [ -n "$att0" ] || return 1   # cannot read the run's attempt now: nothing to compare a later read with, so never confirm (a failed first read used to make any later read look like progress)
  for i in 1 2 3; do
    for w in 1 2 3 4 5 6; do
      st="$(gh run view "$id" --repo "$REPO" --json status --jq .status 2>/dev/null)" || st=""
      [ "$st" = completed ] && break
      sleep "${RERUN_WAIT:-10}"
    done
    gh run rerun "$id" --repo "$REPO" "$@" >/dev/null 2>&1
    sleep "${RERUN_VERIFY_SLEEP:-5}"
    read -r st2 att2 <<EOV
$(gh run view "$id" --repo "$REPO" --json status,attempt --jq '"\(.status) \(.attempt)"' 2>/dev/null)
EOV
    if [ "$st2" = queued ] || [ "$st2" = in_progress ] || [ "${att2:-0}" -gt "${att0:-0}" ] 2>/dev/null; then return 0; fi
  done
  return 1
}
# A re-run that could not be confirmed is retried on later cycles, at most 3 times per run id, then reported once and left to a human.
rerun_failed_note() { # $1 = id, $2 = what
  local f="$SD/$NAME.rerun-fails-$1" n
  n=$(( $(cat "$f" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$f"
  if [ "$n" -ge 3 ]; then
    echo "$1" >> "$SD/$NAME.rerun-failed"
    log "RERUN-FAILED run $1 ($2): not confirmed after $n cycles x 3 tries, left cancelled; needs a manual re-run"
    return 0
  fi
  log "re-run of run $1 ($2) not confirmed (cycle $n/3), will retry"
}
rerun_gaveup() { grep -qxF "$1" "$SD/$NAME.rerun-failed" 2>/dev/null; }

DE="$HERE/lib/drain_eligible.py"
# Ruling MAIN-GREEN-NOTIFY-1: a main run whose ONLY unfinished job is the notify job (it does no testing: it posts the failure alert) is as good as
# completed. The notify job is `always()` and needs every other job, so once it is queued or running EVERY other job has finished; the run is then treated
# as completed+success only if all other jobs ended success/skipped/neutral. Fails closed: an API error, an empty or 100-job (truncated) list, a notify job
# still `waiting` on its needs, a notify job that already failed/was cancelled, or any other job that is not a clean success keeps the run as it is.
# (stdout is the normalized runs json, so the log line goes to stderr.)
NOTIFY_JOB_RE="${DRAIN_NOTIFY_JOB_RE:-^Notify on failure}"
notify_only_normalize() { # $1 = runs json (newest first); prints the json with qualifying incomplete runs marked completed+success
  local runs="$1" ids id jobs ok=""
  ids="$(printf '%s' "$runs" | python3 -I -c 'import json,sys
print(*[str(x.get("databaseId")) for x in json.load(sys.stdin)[:3] if x.get("status") != "completed" and x.get("databaseId")])' 2>/dev/null)" || { printf '%s' "$runs"; return 0; }
  [ -n "$ids" ] || { printf '%s' "$runs"; return 0; }
  for id in $ids; do
    jobs="$(gh api "repos/$REPO/actions/runs/$id/jobs?per_page=100" 2>/dev/null)" || continue
    if printf '%s' "$jobs" | NOTIFY_RE="$NOTIFY_JOB_RE" python3 -I -c 'import json,os,re,sys
try:
    jobs = json.load(sys.stdin).get("jobs")
except Exception:
    sys.exit(1)
if not isinstance(jobs, list) or not jobs or len(jobs) >= 100:
    sys.exit(1)
rx = re.compile(os.environ["NOTIFY_RE"])
notify = [j for j in jobs if rx.search(j.get("name") or "")]
others = [j for j in jobs if not rx.search(j.get("name") or "")]
if not notify or not others:
    sys.exit(1)
if any(j.get("status") != "completed" or j.get("conclusion") not in ("success", "skipped", "neutral") for j in others):
    sys.exit(1)
# the notify job must be the (only) unfinished piece and must be past its `needs`: queued or running, never waiting, never already failed
if any(j.get("status") not in ("queued", "in_progress") for j in notify):
    sys.exit(1)
sys.exit(0)' 2>/dev/null; then ok="$ok $id"; log "main run $id: only the notify job is unfinished and every other job succeeded/skipped: counted as completed (MAIN-GREEN-NOTIFY-1)" >&2; fi
  done
  [ -n "$ok" ] || { printf '%s' "$runs"; return 0; }
  printf '%s' "$runs" | IDS="$ok" python3 -I -c 'import json,os,sys
ids = set(os.environ["IDS"].split())
rs = json.load(sys.stdin)
for r in rs:
    if str(r.get("databaseId")) in ids:
        r["status"] = "completed"; r["conclusion"] = "success"
print(json.dumps(rs))' 2>/dev/null || printf '%s' "$runs"
}

# MERGE-QUEUE-1 (Ruling MERGE-QUEUE-1): does a green merge_group run cover main's newest commit? Compares git TREE ids (a queue squash gives a new
# commit sha but the same tree), requires the run's `Merge queue gate` job = success, and FAILS CLOSED: an API error, no match, or ANY completed
# non-success merge_group run on the same tree (ambiguity) = not green. Rc 0 = covered (and logs the run).
merge_group_green() {
  local tip tree runs line id sha t gate matched=0 bad=0 ok_id=""
  tip="$(gh api "repos/$REPO/commits/main" --jq .sha 2>/dev/null)" || return 1
  [ "${#tip}" -ge 7 ] || return 1
  tree="$(gh api "repos/$REPO/git/commits/$tip" --jq .tree.sha 2>/dev/null)" || return 1
  [ "${#tree}" -ge 7 ] || return 1
  runs="$(gh run list --repo "$REPO" --event merge_group --workflow "$MAIN_WF" --limit 20 --json databaseId,headSha,status,conclusion 2>/dev/null)" || return 1
  while IFS=' ' read -r id sha st conc; do
    [ -n "$id" ] || continue
    [ "$st" = completed ] || continue
    t="$(gh api "repos/$REPO/git/commits/$sha" --jq .tree.sha 2>/dev/null)" || return 1
    [ "$t" = "$tree" ] || continue
    matched=$((matched + 1))
    if [ "$conc" != success ]; then bad=$((bad + 1)); continue; fi
    gate="$(gh run view "$id" --repo "$REPO" --json jobs --jq '.jobs[] | select(.name == "Merge queue gate") | .conclusion' 2>/dev/null)" || return 1
    if [ "$gate" = success ] && [ -z "$ok_id" ]; then ok_id="$id"; elif [ "$gate" != success ]; then bad=$((bad + 1)); fi
  done <<EOR
$(printf '%s' "$runs" | python3 -I -c 'import json,sys
for r in json.load(sys.stdin): print(r.get("databaseId"), r.get("headSha"), r.get("status"), r.get("conclusion") or "-")' 2>/dev/null)
EOR
  [ "$matched" -gt 0 ] && [ "$bad" -eq 0 ] && [ -n "$ok_id" ] || return 1
  log "main ${tip:0:8} is covered by green merge_group run $ok_id (same tree ${tree:0:8}): counted as main's green"
  return 0
}

# MAIN GATE. Sets MAIN_VERDICT (green|full|red|pending|unverified|unknown|off), MAIN_SHA, MAIN_AHEAD. Rc 0 = may merge ordinary PRs.
main_gate() {
  MAIN_VERDICT=off; MAIN_SHA=-; MAIN_AHEAD=0
  [ "$MAIN_WF" = none ] && return 0
  local runs green ahead v rid att
  runs="$(gh run list --repo "$REPO" --branch main --event push --workflow "$MAIN_WF" --limit 15 --json databaseId,headSha,status,conclusion,attempt 2>/dev/null)" || { MAIN_VERDICT=unknown; return 1; }
  runs="$(notify_only_normalize "$runs")"
  green="$(printf '%s' "$runs" | python3 -I -c 'import json,sys
for r in json.load(sys.stdin):
    if r.get("status") == "completed" and r.get("conclusion") == "success": print(r["headSha"]); break' 2>/dev/null)"
  ahead=0
  if [ -n "$green" ]; then
    ahead="$(gh api "repos/$REPO/compare/$green...main" 2>/dev/null | python3 -I -c 'import json,sys;print(json.load(sys.stdin).get("ahead_by",99))' 2>/dev/null)" || ahead=99
    case "$ahead" in ''|*[!0-9]*) ahead=99 ;; esac
  else ahead=99; fi
  MAIN_AHEAD="$ahead"
  read -r v MAIN_SHA rid att <<EOV
$(printf '%s' "$runs" | python3 -I "$DE" --mode main --max-ahead "$MAX_AHEAD" --ahead "$ahead" 2>/dev/null || echo "unknown - 0 0")
EOV
  MAIN_VERDICT="${v:-unknown}"
  # MERGE-QUEUE-1: a queue merge fires a push run that repeats a lane the merge group already proved. If main's newest commit has the SAME TREE as a
  # merge_group run whose `Merge queue gate` succeeded, that run counts as main's green (only upgrades pending / unverified / full, never red).
  case "$MAIN_VERDICT" in pending|unverified|full) merge_group_green && { MAIN_VERDICT=green; MAIN_AHEAD=0; } ;; esac
  if [ "$REPORT" = 0 ] && [ "$MAIN_VERDICT" = unverified ] && [ "${rid:-0}" -gt 0 ] && [ ! -f "$SD/$NAME.healed-main-$rid-a$att" ] && ! rerun_gaveup "$rid"; then
    # G74: the newest main commit has no completed run: ask for one, and confirm it took (marked done only once it did)
    if rerun_verified "$rid"; then : > "$SD/$NAME.healed-main-$rid-a$att"; log "main run $rid on $MAIN_SHA ended cancelled: re-run confirmed"
    else rerun_failed_note "$rid" "main on $MAIN_SHA"; fi
  fi
  case "$MAIN_VERDICT" in green|off) return 0 ;; *) return 1 ;; esac
}

# G47: re-run cancelled/timed-out runs of otherwise-eligible PRs. Caller guarantees main is green with room and nothing pending.
heal_pass() { # $1 = how many PRs may be healed this cycle
  local room="$1" p sha id att n=0
  [ "$room" -gt 0 ] || return 0
  while read -r p sha; do
    [ -n "$p" ] || continue
    [ "$n" -lt "$room" ] || break
    if [ "$REVIEWED" = 1 ]; then read_review "$sha"; [ "$REVIEW" = ok ] || continue; fi   # no CI time for a PR that could not merge anyway
    gh run list --repo "$REPO" --commit "$sha" --limit 60 --json databaseId,workflowName,status,conclusion,attempt 2>/dev/null \
      | python3 -I "$DE" --mode runs 2>/dev/null | while read -r id att; do
        [ -n "$id" ] || continue
        [ -f "$SD/$NAME.healed-$id-a$att" ] && continue
        [ "${att:-1}" -ge 20 ] && continue   # main-first preemption counts too, but not forever
        rerun_gaveup "$id" && continue
        if rerun_verified "$id" --failed; then : > "$SD/$NAME.healed-$id-a$att"; log "HEAL #$p re-run $id confirmed (cancelled on ${sha:0:8})"
        else rerun_failed_note "$id" "heal #$p"; fi
      done
    n=$((n + 1))
  done <<EOH
$(printf '%s' "$RAW" | python3 -I "$DE" --mode heal 2>/dev/null | sort -n)
EOH
}

# Ruling MONEY-SHA-1 (supersedes DRAIN-MONEY-2's label-vs-commit-date check, which the review of 2026-11-17 showed fails open on an API error and trusts a
# client-set committer date): a `risky` PR merges only when the controller has set the commit status `controller/money-review` = success on the EXACT
# head sha (`gh api repos/<repo>/statuses/<sha> -f state=success -f context=controller/money-review`), after the independent review. A new head has no
# such status, so a PASS covers one head by construction. Any fetch error, empty list or non-list body = refuse.
MONEY_CONTEXT="controller/money-review"
# Only a status created by one of the accounts in $OS_MONEY_STATUS_CREATORS (os.env / os-config.sh, read through os_config_load; no literal here) counts:
# any workflow of a PR can post a status with GITHUB_TOKEN (creator github-actions[bot]), so a PR could approve itself. Empty or unset after config load
# = NOBODY is allowed: every risky PR is refused (logged once per cycle). Residual: agents share the controller's gh account, so this stops workflow
# self-approval, not a rogue agent; the controller-only rule stays procedural.
MONEY_CREATORS="${OS_MONEY_STATUS_CREATORS:-}"
MONEY_CREATORS="${MONEY_CREATORS//[[:space:]]/,}"
money_at_head() { # $1 = PR, $2 = head sha
  local st rc
  if [ -z "${MONEY_CREATORS//,/}" ]; then log "money creators not configured (OS_MONEY_STATUS_CREATORS empty): refusing every risky PR"; return 1; fi
  st="$(mktemp)"
  if ! gh api "repos/$REPO/commits/$2/statuses" --paginate > "$st" 2>/dev/null; then rm -f "$st"; return 1; fi
  python3 -I "$DE" --mode status-ok --context "$MONEY_CONTEXT" --creators "$MONEY_CREATORS" --file "$st" 2>/dev/null; rc=$?
  rm -f "$st"; return $rc
}

# ---- --reviewed-only ----
STF="$TMPD/statuses"
read_review() { # $1 = head sha. Sets REVIEW (ok|none|rejected|nosession|unreadable) and leaves the head's statuses in $STF
  if gh api "repos/$REPO/commits/$1/statuses" --paginate > "$STF" 2>/dev/null; then REVIEW="$(python3 -I "$DE" --mode review --creators "$MONEY_CREATORS" --file "$STF" 2>/dev/null)"; else REVIEW=unreadable; fi
  REVIEW="${REVIEW:-unreadable}"
}
# HAS_QUEUE + QUEUE (" <pr>:<head> ..."). No queue (null) is an answer; an unreadable one is not: rc 1
read_queue() {
  local out
  out="$(gh api graphql -f query='query($o:String!,$n:String!){repository(owner:$o,name:$n){mergeQueue(branch:"main"){entries(first:100){nodes{pullRequest{number headRefOid}}}}}}' -f o="${REPO%%/*}" -f n="${REPO##*/}" 2>/dev/null)" || return 1
  out="$(printf '%s' "$out" | python3 -I -c 'import json,sys
q=json.load(sys.stdin)["data"]["repository"]["mergeQueue"]
print(0 if q is None else 1, *["%d:%s" % (e["pullRequest"]["number"], e["pullRequest"]["headRefOid"]) for e in (q or {"entries":{"nodes":[]}})["entries"]["nodes"]])' 2>/dev/null)" || return 1
  HAS_QUEUE="${out%% *}"; QUEUE=" ${out#"$HAS_QUEUE"} "
}
checkout_on_main() { [ "$(git -C "$DIR" rev-parse --abbrev-ref HEAD 2>/dev/null)" = main ]; }
# The gate and the list of required checks come from the checkout, and nobody else pulls it while no session runs
refresh_checkout() { # rc 0 only when the checkout IS main's tip now: a gate older than main's (or ahead of it) merges nothing
  # shellcheck disable=SC2015
  git -C "$DIR" -c http.lowSpeedLimit=1 -c http.lowSpeedTime=60 fetch -q origin main </dev/null 2>/dev/null && git -C "$DIR" -c core.hooksPath=/dev/null merge -q --ff-only refs/remotes/origin/main >/dev/null 2>&1 \
    && [ "$(git -C "$DIR" rev-parse HEAD 2>/dev/null)" = "$(git -C "$DIR" rev-parse refs/remotes/origin/main 2>/dev/null)" ] && return 0
  log "gate not refreshed: checkout $DIR cannot be brought to main's tip (it is at $(git -C "$DIR" rev-parse --short HEAD 2>/dev/null)); merging nothing"
  return 1
}
# stdin: list_ready rows. Prints the rows that may go to the gate; every other one is noted and logged (stderr, stdout is the list)
reviewed_filter() {
  local p sha risky passed fixes money airisky n last why
  while read -r p sha risky passed fixes money airisky; do
    [ -n "$p" ] || continue
    case "$QUEUE" in *" $p:"*) continue ;; esac   # noted by queue_notes
    read_review "$sha"; why=""
    case "$REVIEW" in
      ok) ;;
      rejected) note rejected "$p" "the review of this version said no"; log "HOLD #$p ${sha:0:8} review said no" >&2; continue ;;
      none) why="no review of this version (${sha:0:8})" ;; nosession) why="the review names no session=<id>" ;; *) why="the review could not be read" ;;
    esac
    [ -n "$why" ] || [ "$money" != 1 ] || python3 -I "$DE" --mode status-ok --context "$MONEY_CONTEXT" --creators "$MONEY_CREATORS" --file "$STF" 2>/dev/null || why="no money review of this version"
    if [ -n "$why" ]; then note review "$p" "$why"; log "HOLD #$p ${sha:0:8} waits for a review: $why" >&2; continue; fi
    if [ "$risky" = 1 ] && [ "$passed" != 1 ]; then why="label ai-review-passed is missing"
    elif [ "$airisky" = 1 ] && ! python3 -I "$DE" --mode status-ok --context "AI review" --creators "github-actions[bot]" --file "$STF" 2>/dev/null && ! review_ok "$sha"; then why="no clean AI review of this version"; fi
    if [ -n "$why" ]; then note ai "$p" "$why"; log "HOLD #$p ${sha:0:8} $why" >&2; continue; fi
    read -r n last 2>/dev/null < "$SD/$NAME.queued.$p.$sha" || { n=0; last=0; }
    if [ "${n:-0}" -ge "$QUEUE_CAP" ]; then note dropped "$p" "queued $n times and still not merged: needs a person"; log "HOLD #$p ${sha:0:8} queued $n times on this head: given up" >&2; continue; fi
    if [ "${n:-0}" -gt 0 ] && [ $(($(epoch) - last)) -lt 600 ]; then note dropped "$p" "queued $n of $QUEUE_CAP times; tried again in a few minutes"; continue; fi
    printf '%s\n' "$p $sha $risky $passed $fixes $money $airisky"
  done
}
# A queued PR merges without the drain: name one whose review is missing or was taken back (it may have been queued before the switch)
queue_notes() {
  local e
  for e in $QUEUE; do
    read_review "${e#*:}"
    if [ "$REVIEW" = ok ]; then note queue "${e%%:*}"; else note queue-unreviewed "${e%%:*}" "review: $REVIEW"; log "WARNING #${e%%:*} is in the merge queue without a valid review ($REVIEW): GitHub may merge it; take it out of the queue on GitHub to stop it"; fi
  done
}
# Notes for every PR, then the filter. Sets READY. $1 = states, $2 = ready rows
reviewed_pass() {
  local p sha st why
  : > "$NOTES"
  while read -r p sha st why; do
    [ -n "$p" ] || continue
    note "$st" "$p" "$why"
    if [ "$st" = ready ] && ! grep -q "^$p " <<<"$2"; then note review "$p" "label money-review-passed is missing"; fi
  done <<<"$1"
  queue_notes
  READY="$(reviewed_filter <<<"$2")"
}
publish_report() { { cat "$NOTES"; printf 'main\t%s\n' "$MAIN_VERDICT"; } > "$SD/$NAME.report.tmp" && mv "$SD/$NAME.report.tmp" "$SD/$NAME.report"; }
report() {
  local raw states ready p sha rest out full=()
  [ "$REPORT" = 2 ] && full=(--full)
  if ! { raw="$(list_raw)" && states="$(printf '%s' "$raw" | list_states)" && ready="$(printf '%s' "$raw" | list_ready)" && read_queue; }; then echo "$NAME: GitHub could not be read, so it is not known what can merge"; return 3; fi
  reviewed_pass "$states" "$ready"
  while read -r p sha rest; do
    [ -n "$p" ] || continue
    out="$(cd "$DIR" && MERGE_GATE_MERGE_CMD=false MERGE_GATE_MAX_TICKS=1 "$GATE" "$p" "$sha" --repo "$REPO" --polls 1 --interval 0 --max-wait-min 0 --dry-run 2>&1 </dev/null)" || note gate "$p" "$(tail -1 <<<"$out" | cut -c1-300)"
  done <<<"$READY"
  main_gate >/dev/null 2>&1; checkout_on_main || MAIN_VERDICT=checkout
  { cat "$NOTES"; printf 'main\t%s\n' "$MAIN_VERDICT"; } | python3 -I "$DE" --mode summary --name "$NAME" ${full[@]+"${full[@]}"}
}

# DRAIN-STARVE-1: requeue runs of fixes-main-red PR heads that sat queued too long. Runs every cycle, whatever main's state (main is red when this matters).
starve_pass() {
  local p sha id att now n last
  now="$(epoch)"
  while read -r p sha; do
    [ -n "$p" ] || continue
    gh run list --repo "$REPO" --commit "$sha" --limit 60 --json databaseId,status,createdAt,attempt 2>/dev/null \
      | python3 -I "$DE" --mode starved --min "$STARVE_MIN" 2>/dev/null | while read -r id att; do
        [ -n "$id" ] || continue
        rerun_gaveup "$id" && continue
        # Per RUN ID, not per attempt: `createdAt` does not move on a re-run, so a re-queued run still looks old and an attempt-keyed marker never
        # matched (the review of 2026-11-17: an endless cancel / re-run loop). At most $STARVE_CAP requeues per run id, at least $STARVE_MIN min apart.
        n="$(read_int "$SD/$NAME.starve-n-$id")"; last="$(read_int "$SD/$NAME.starve-t-$id")"
        [ "$n" -ge "$STARVE_CAP" ] && continue
        [ "$last" -gt 0 ] && [ $((now - last)) -lt $((STARVE_MIN * 60)) ] && continue
        # cancel, then re-run and CONFIRM it is queued again; counted only once it is (a cancelled run that never came back is what took #811's CI
        # and a main run out on 2026-11-17)
        if [ -f "$SD/$NAME.rerun-fails-$id" ] || gh run cancel "$id" --repo "$REPO" >/dev/null 2>&1; then
          # (a later cycle after a failed re-run only retries the re-run: the run is already cancelled, never cancel it twice)
          if rerun_verified "$id"; then echo $((n + 1)) > "$SD/$NAME.starve-n-$id"; echo "$now" > "$SD/$NAME.starve-t-$id"; log "STARVE #$p run $id queued >${STARVE_MIN}m: cancelled and re-queued (confirmed, $((n + 1))/$STARVE_CAP)"
          else rerun_failed_note "$id" "starve #$p"; fi
        else echo "$STARVE_CAP" > "$SD/$NAME.starve-n-$id"; fi   # cancel refused (409 ghost, holds no runner): never retried
      done
  done <<EOS
$(gh pr list --repo "$REPO" --state open --base main --label fixes-main-red --limit 30 --json number,headRefOid,labels --jq '.[]|select(all(.labels[]; .name != "hold"))|"\(.number) \(.headRefOid)"' 2>/dev/null)
EOS
}

# MAIN-RED-FREEZE-1: main is red -> cancel queued runs that are not main's fix. Runs only when --freeze is on and the verdict is `red`
# (not pending / unverified / unknown: a main run in progress or unreadable CI is no reason to cancel other people's work).
freeze_pass() {
  [ "$FREEZE" = 1 ] && [ "$MAIN_VERDICT" = red ] || return 0
  local keep id br sha wf att cout crc
  keep="$(gh pr list --repo "$REPO" --state open --label fixes-main-red --limit 30 --json headRefName --jq '[.[].headRefName]|join(",")' 2>/dev/null)" || return 0
  gh run list --repo "$REPO" --status queued --limit 300 --json databaseId,headBranch,headSha,workflowName,attempt 2>/dev/null \
    | python3 -I "$DE" --mode freeze --keep "$keep" 2>/dev/null | while IFS=$'\t' read -r id br sha wf att; do
      [ -n "$id" ] || continue
      grep -qxF "$id" "$SD/$NAME.frozen-ghost" 2>/dev/null && continue
      grep -q "^$id	" "$SD/$NAME.frozen" 2>/dev/null && continue
      cout="$(gh run cancel "$id" --repo "$REPO" 2>&1)"; crc=$?
      if [ "$crc" = 0 ]; then
        printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$br" "$sha" "$wf" "$att" >> "$SD/$NAME.frozen"
        log "FREEZE main red: cancelled queued run $id ($wf on $br)"
      elif grep -q "409" <<<"$cout"; then echo "$id" >> "$SD/$NAME.frozen-ghost"   # 409: a ghost that holds no runner, never retried
      else log "FREEZE: cancel of run $id failed (not a 409, will retry): $(printf '%s' "$cout" | head -c 120)"; fi
    done
}

# Main is green again: re-run the frozen runs of the oldest --thaw-top PRs (AI review first), drop them from the record.
thaw_pass() {
  [ "$FREEZE" = 1 ] && [ "$MAIN_VERDICT" = green ] && [ -s "$SD/$NAME.frozen" ] || return 0
  local order batch id br sha wf att n=0 opens cur
  order="$(gh pr list --repo "$REPO" --state open --base main --limit 100 --json number,headRefName --jq 'sort_by(.number)|map(.headRefName)|join(",")' 2>/dev/null)" || return 0
  # a frozen run is re-run only while its PR is still open on the head it was frozen at (the sha is stored abbreviated: compare by prefix)
  opens="$(gh pr list --repo "$REPO" --state open --base main --limit 100 --json headRefName,headRefOid --jq '.[]|"\(.headRefName)=\(.headRefOid)"' 2>/dev/null)" || return 0
  batch="$(python3 -I "$DE" --mode thaw --branches "$order" --top "$THAW_TOP" < "$SD/$NAME.frozen" 2>/dev/null)"
  [ -n "$batch" ] || return 0
  while IFS=$'\t' read -r id br sha wf att; do
    [ -n "$id" ] || continue
    cur="$(printf '%s\n' "$opens" | sed -n "s|^$br=||p" | head -1)"
    if [ -z "$cur" ] || [ "${cur#"$sha"}" = "$cur" ]; then
      log "THAW run $id dropped: ${cur:+head moved on }${cur:-PR closed or not open} ($wf on $br)"
      grep -v "^$id	" "$SD/$NAME.frozen" > "$SD/$NAME.frozen.tmp" 2>/dev/null; mv "$SD/$NAME.frozen.tmp" "$SD/$NAME.frozen"; continue
    fi
    if rerun_verified "$id"; then log "THAW main green: re-run $id confirmed ($wf on $br)"
    else rerun_failed_note "$id" "thaw $wf on $br"; rerun_gaveup "$id" || continue   # keep it in the record for the next cycle
    fi
    grep -v "^$id	" "$SD/$NAME.frozen" > "$SD/$NAME.frozen.tmp" 2>/dev/null; mv "$SD/$NAME.frozen.tmp" "$SD/$NAME.frozen"
    n=$((n + 1))
  done <<EOT
$batch
EOT
}

cycle() {
  local ready rc now merged=0 eligible=0 held=0 p sha risky passed fk fail_at oldest_held hf a
  now="$(epoch)"
  local raw states nstates line
  if [ "$REVIEWED" = 1 ]; then
    if ! checkout_on_main; then log "checkout $DIR is not on main: its merge gate is not main's, merging nothing"; : > "$NOTES"; MAIN_VERDICT=checkout; publish_report; BLIND_WHY="the checkout $DIR is not on main"; return 3; fi
    if ! refresh_checkout; then : > "$NOTES"; MAIN_VERDICT=checkout; publish_report; BLIND_WHY="the checkout $DIR cannot be brought to main's tip (gate not refreshed)"; return 3; fi
  fi
  raw="$(list_raw)"; rc=$?; RAW="$raw"
  if [ "$rc" -eq 0 ]; then ready="$(printf '%s' "$raw" | list_ready)"; rc=$?; fi
  if [ "$rc" -eq 0 ]; then states="$(printf '%s' "$raw" | list_states)"; rc=$?; fi
  if [ "$rc" -ne 0 ]; then log "cannot read PRs of $REPO; skipping this cycle (no progress claimed, no stall judged)"; BLIND_WHY="GitHub cannot be read"; return 3; fi
  nstates="$(printf '%s' "$states" | grep -c .)"
  log "considering $nstates PRs"
  while IFS= read -r line; do [ -n "$line" ] && log "PR #${line%% *} ${line#* }"; done <<EOS
$states
EOS
  if [ "$EXPLICIT" = 1 ] && [ "$nstates" -eq 0 ] && [ "$FIRST_CYCLE" = 1 ]; then
    log "explicit PR list (${PRLIST[*]}): none of them is open into main; exiting 4"; exit 4
  fi
  FIRST_CYCLE=0
  oldest_held=0
  if [ "$REVIEWED" = 1 ]; then
    read_queue || { log "cannot read the merge queue of $REPO; skipping this cycle"; BLIND_WHY="the merge queue cannot be read"; return 3; }
    reviewed_pass "$states" "$ready"; ready="$READY"
    held="$(cut -f1,2 "$NOTES" | grep -cE '^(review|rejected|ai|dropped)	')"
  fi
  local gate_ok=1 fixes_only=0 heal_room ahead0 ahead_eff
  starve_pass
  main_gate || gate_ok=0
  if [ "$MAIN_VERDICT" = unknown ]; then UNK_STREAK=$(( $(read_int "$SD/$NAME.unknown-streak") + 1 )); else UNK_STREAK=0; fi
  echo "$UNK_STREAK" > "$SD/$NAME.unknown-streak"
  [ "$REVIEWED" = 1 ] && publish_report
  freeze_pass
  thaw_pass
  if [ "$gate_ok" = 0 ]; then
    if [ "$MAIN_VERDICT" = unknown ]; then
      log "main CI unreadable ($MAIN_WF), streak $UNK_STREAK: merging nothing this cycle"
      [ "$UNK_STREAK" -ge 3 ] && log "ALERT: no main $MAIN_WF run could be read for $UNK_STREAK cycles in a row; if the workflow name is wrong pass --main-workflow, or --main-workflow none"
      return 3
    fi
    log "main not green ($MAIN_VERDICT $MAIN_SHA, +$MAIN_AHEAD since green): only fixes-main-red PRs"; fixes_only=1
  elif [ "$MAIN_VERDICT" = green ]; then
    heal_room=$((MAX_AHEAD - MAIN_AHEAD)); [ "$heal_room" -gt "$MAX_BUILDERS" ] && heal_room="$MAX_BUILDERS"; [ "$heal_room" -gt 0 ] && heal_pass "$heal_room"
  fi
  ahead0="$MAIN_AHEAD"
  [ "$REVIEWED" = 1 ] && ahead0=$((ahead0 + $(wc -w <<<"$QUEUE")))   # what is in the merge queue is already on its way
  while read -r p sha risky passed fixes moneyneeded airisky; do
    [ -n "$p" ] || continue
    ahead_eff=$((ahead0 + merged)); [ "$MAIN_AHEAD" -gt "$ahead_eff" ] && ahead_eff="$MAIN_AHEAD"
    if [ "$MAIN_VERDICT" != off ] && [ "$ahead_eff" -ge "$MAX_AHEAD" ] && [ "$fixes_only" = 0 ]; then log "batch full ($MAX_AHEAD merges on the last green main): waiting for main CI"; break; fi
    if [ "$HOLD" = 1 ] && [ "$risky" = 1 ] && [ "$passed" != 1 ]; then
      held=$((held + 1)); log "HOLD #$p risky, awaiting ai-review-passed"
      hf="$SD/$NAME.held.$p"; [ -f "$hf" ] || epoch > "$hf"
      continue
    fi
    # the label is not review: with --hold-risky a risky-path PR (the AI-review workflow's own label; a money-only `risky` PR rides money-review-passed) also needs a clean '$REVIEW_WF' CONCLUSION at this exact head (a failed review is `completed` too)
    if [ "$HOLD" = 1 ] && [ "$REVIEWED" = 0 ] && [ "${airisky:-0}" = 1 ] && ! review_ok "$sha"; then
      held=$((held + 1)); log "PR #$p ${sha:0:8} HOLD risky, label present but no clean '$REVIEW_WF' conclusion at this head"
      hf="$SD/$NAME.held.$p"; [ -f "$hf" ] || epoch > "$hf"
      continue
    fi
    eligible=$((eligible + 1))
    if [ "$fixes_only" = 1 ]; then
      # red main: only a PR labelled fixes-main-red may merge, one per cycle, and only when main is red (not pending/full/unverified)
      if [ "$fixes" != 1 ] || [ "$MAIN_VERDICT" != red ] || [ "$merged" -gt 0 ]; then continue; fi
    fi
    if [ "$moneyneeded" = 1 ] && ! money_at_head "$p" "$sha"; then log "HOLD #$p no ${MONEY_CONTEXT} success on head ${sha:0:8} (a PASS covers one head; fetch errors refuse)"; continue; fi
    # Re-read main before EVERY gate call (a gate waits up to --max-wait-min, so main can turn red or pending between two merges of one cycle).
    if [ "$merged" -gt 0 ] || [ "$fixes_only" = 0 ]; then
      if main_gate; then :; else
        if [ "$MAIN_VERDICT" = unknown ]; then log "main CI unreadable before gating #$p: stopping this cycle"; break; fi
        if [ "$fixes" != 1 ] || [ "$MAIN_VERDICT" != red ] || [ "$merged" -gt 0 ]; then log "main is $MAIN_VERDICT ($MAIN_SHA) before gating #$p: not gating"; continue; fi
      fi
      ahead_eff=$((ahead0 + merged)); [ "$MAIN_AHEAD" -gt "$ahead_eff" ] && ahead_eff="$MAIN_AHEAD"
      if [ "$MAIN_VERDICT" != off ] && [ "$MAIN_VERDICT" != red ] && [ "$ahead_eff" -ge "$MAX_AHEAD" ]; then log "batch full ($MAX_AHEAD ahead of the last green main): waiting for main CI"; break; fi
    fi
    fk="$SD/$NAME.failed.$p.$sha"; fail_at="$(read_int "$fk")"
    if [ "$fail_at" -gt 0 ] && [ $((now - fail_at)) -lt 600 ]; then log "skip #$p ${sha:0:8}: gate failed $((now - fail_at))s ago"; note gate "$p" "$(cat "$fk.why" 2>/dev/null)"; [ "$REVIEWED" = 1 ] && publish_report; continue; fi
    gate_running "$p" && { log "skip #$p: a gate is already running"; continue; }
    si_acquire "drain-$NAME-pr$p" >/dev/null 2>&1 || { log "skip #$p: another drain holds it"; continue; }
    # a stop file or a switch-off that came while earlier gates were polling: no further gate starts (reviewed-merge.sh reads them again right before the merge)
    if halted || [ ! -f "$ENABLED" ]; then log "drain $NAME: stopped or switched off during the cycle; no further gate"; si_release "drain-$NAME-pr$p"; break; fi
    log "gate #$p ${sha:0:8}"
    # run from the TARGET checkout: the gate derives the required checks from <cwd toplevel>/.github/workflows (launchd's cwd is /)
    if [ "$REVIEWED" = 1 ]; then
      export MERGE_GATE_MERGE_CMD DRAIN_NAME="$NAME" DRAIN_STATE_DIR="$SD" DRAIN_GLOBAL_STOP="$GLOBAL_STOP" DRAIN_BASE=main
      # shellcheck disable=SC2016,SC2089  # $repo $pr $sha are the gate's own variables, expanded when it evals this
      MERGE_GATE_MERGE_CMD="bash $(printf %q "$HERE/lib/reviewed-merge.sh")"' "$repo" "$pr" "$sha" '"$(printf %q "$MONEY_CREATORS") $(printf %q "$DIR") $(printf %q "$GATE")"
    fi
    if ( cd "$DIR" && "$GATE" "$p" "$sha" --repo "$REPO" --interval 30 --max-wait-min "$MAXWAIT" ) 2>&1 | tee "$TMPD/gate.out"; then
      if [ "$HAS_QUEUE" = 1 ]; then
        local qn=0; read -r qn _ 2>/dev/null < "$SD/$NAME.queued.$p.$sha" || qn=0
        echo "$((qn + 1)) $(epoch)" > "$SD/$NAME.queued.$p.$sha"; log "QUEUED #$p ${sha:0:8} (time $((qn + 1)) of $QUEUE_CAP): GitHub merges it when the queue is green"; note queue "$p"
      else log "MERGED #$p"; note merged "$p"; fi
      merged=$((merged + 1)); epoch > "$PROG"; rm -f "$SD/$NAME.held.$p"
    else
      log "gate failed #$p ${sha:0:8}"; epoch > "$fk"; note gate "$p" "$(tail -1 "$TMPD/gate.out" | cut -c1-300)"; cut -c1-300 "$TMPD/gate.out" | tail -1 > "$fk.why"
    fi
    [ "$REVIEWED" = 1 ] && publish_report
    si_release "drain-$NAME-pr$p"
  done <<EOF2
$ready
EOF2
  # forget held markers of PRs that are no longer held (merged, closed, or reviewed)
  for hf in "$SD/$NAME.held."*; do
    [ -f "$hf" ] || continue; p="${hf##*.held.}"
    printf '%s\n' "$ready" | awk -v n="$p" '$1==n && $4!=1 {f=1} END{exit !f}' || rm -f "$hf"
  done
  # nothing waiting is progress; a merge already stamped it
  [ "$eligible" -eq 0 ] && epoch > "$PROG"
  for hf in "$SD/$NAME.held."*; do
    [ -f "$hf" ] || continue
    a="$(read_int "$hf")"
    if [ "$oldest_held" -eq 0 ] || [ "$a" -lt "$oldest_held" ]; then oldest_held="$a"; fi
  done
  CYC_ELIGIBLE="$eligible"; CYC_HELD="$held"; CYC_MERGED="$merged"; CYC_OLDEST_HELD="$oldest_held"
  return 0
}

heartbeat() { # $1 = cycle rc
  local now prog stalled=0 heldlong=0 stall_age=0 findings="[]" summary last
  now="$(epoch)"; prog="$(read_int "$PROG")"; [ "$prog" -gt 0 ] || { epoch > "$PROG"; prog="$now"; }
  if [ "$1" = 0 ]; then
    stall_age=$(( (now - prog) / 60 ))
    [ "${CYC_ELIGIBLE:-0}" -gt 0 ] && [ "$stall_age" -ge "$STALL_MIN" ] && stalled=1
    [ "${CYC_OLDEST_HELD:-0}" -gt 0 ] && [ $(( (now - CYC_OLDEST_HELD) / 60 )) -ge "$HELD_MIN" ] && heldlong=1
    findings="$(python3 -I - "$REPO" "$NAME" "$stalled" "$heldlong" "${CYC_ELIGIBLE:-0}" "${CYC_HELD:-0}" "$stall_age" "$STALL_MIN" "$HELD_MIN" <<'PY'
import json, sys
repo, name, stalled, held, elig, nheld, age, smin, hmin = sys.argv[1:10]
out = []
if stalled == "1":
    out.append({"source": "drain-" + name, "kind": "drain-stall", "key": repo, "repo": repo, "severity": "P1",
                "title": "drain for %s is stalled: %s green PR(s) waiting, no merge for %s min" % (repo, elig, age),
                "detail": {"eligible": int(elig), "minutesWithoutProgress": int(age), "stallMin": int(smin)}})
if held == "1":
    out.append({"source": "drain-" + name, "kind": "drain-held", "key": repo + "|held", "repo": repo, "severity": "P2",
                "title": "%s risky PR(s) in %s have waited over %s min for ai-review-passed (is the review secret set?)" % (nheld, repo, hmin),
                "detail": {"held": int(nheld), "heldMin": int(hmin)}})
print(json.dumps(out))
PY
)"
  fi
  # a drain that cannot read main's workflow merges NOTHING and used to say nothing (wrong --main-workflow name = `runs []` = unknown, forever)
  if [ "$(read_int "$SD/$NAME.unknown-streak")" -ge 3 ]; then
    findings="$(python3 -I -c 'import json,sys; f=json.loads(sys.argv[1]); f.append({"source":"drain-"+sys.argv[3],"kind":"drain-main-unreadable","key":sys.argv[2]+"|main","repo":sys.argv[2],"severity":"P1","title":"drain for %s cannot read main workflow %s: nothing merges (wrong --main-workflow name?)" % (sys.argv[2], sys.argv[4]),"detail":{"streak":int(sys.argv[5]),"mainWorkflow":sys.argv[4]}}); print(json.dumps(f))' "$findings" "$REPO" "$NAME" "$MAIN_WF" "$(read_int "$SD/$NAME.unknown-streak")")"
  fi
  # BLIND: nothing could be read (GitHub, the merge queue) or the checkout cannot reach main's tip, cycle after cycle. One finding, through the same
  # brain path as the stall finding; the brain alerts once per finding and clears it when a later snapshot leaves it out.
  local blind=0 blind_min=0
  if [ -n "${BLIND_WHY:-}" ]; then
    [ "$(read_int "$SD/$NAME.blind-since")" -gt 0 ] || echo "$now" > "$SD/$NAME.blind-since"
    blind_min=$(( (now - $(read_int "$SD/$NAME.blind-since")) / 60 ))
    [ "$blind_min" -ge "${DRAIN_BLIND_MIN:-30}" ] && blind=1
  else rm -f "$SD/$NAME.blind-since"; fi
  if [ "$blind" = 1 ]; then
    findings="$(python3 -I -c 'import json,sys; f=json.loads(sys.argv[1]); f.append({"source":"drain-"+sys.argv[3],"kind":"drain-blind","key":sys.argv[2]+"|blind","repo":sys.argv[2],"severity":"P1","title":"drain for %s has merged nothing for %s min: %s" % (sys.argv[2], sys.argv[5], sys.argv[4]),"detail":{"minutes":int(sys.argv[5]),"why":sys.argv[4]}}); print(json.dumps(f))' "$findings" "$REPO" "$NAME" "$BLIND_WHY" "$blind_min")"
  fi
  summary="eligible=${CYC_ELIGIBLE:-?} held=${CYC_HELD:-?} merged=${CYC_MERGED:-0} stalled=$stalled"
  printf '{"at":%s,"cycleRc":%s,"stalled":%s,"heldLong":%s,"minutesWithoutProgress":%s}\n' "$now" "$1" \
    "$([ "$stalled" = 1 ] && echo true || echo false)" "$([ "$heldlong" = 1 ] && echo true || echo false)" "$stall_age" > "$HB"
  if command -v write_status >/dev/null 2>&1; then
    if [ "$stalled" = 1 ] || [ "$blind" = 1 ]; then write_status "drain-$NAME" false "$summary" '{}'; else write_status "drain-$NAME" true "$summary" '{}'; fi
  fi
  [ "$1" = 0 ] || [ "$blind" = 1 ] || [ "$(read_int "$SD/$NAME.unknown-streak")" -ge 3 ] || return 0
  last="$(read_int "$POSTED")"
  # post every 10 min, and at once when the finding set changed (opened or cleared)
  if [ $((now - last)) -ge 600 ] || [ "$findings" != "$(cat "$SD/$NAME.last-findings" 2>/dev/null)" ]; then
    if command -v _brain_env >/dev/null 2>&1; then
      _brain_env
      if [ -n "${OS_BRAIN_URL:-}" ] && [ -n "${INGEST_TOKEN:-}" ] && [ "${DRY_RUN:-0}" != 1 ]; then
        python3 -I -c 'import json,sys; print(json.dumps({"findings": json.loads(sys.argv[1]), "reconcile": {"source": "drain-" + sys.argv[2], "keep": []}}))' "$findings" "$NAME" > "$SD/$NAME.snapshot.json"
        if curl -fsS -m 30 -o /dev/null -X POST "${OS_BRAIN_URL%/}/findings" -H "Authorization: Bearer $INGEST_TOKEN" -H 'content-type: application/json' --data-binary "@$SD/$NAME.snapshot.json" 2>/dev/null; then
          epoch > "$POSTED"; printf '%s' "$findings" > "$SD/$NAME.last-findings"
        else log "brain unreachable: heartbeat not delivered (local heartbeat file is current)"; fi
      fi
    fi
  fi
}

if [ "$REPORT" != 0 ]; then report; exit $?; fi
while :; do
  halted && { log "drain $NAME: stop file; exiting"; exit 0; }
  [ -f "$ENABLED" ] || { log "drain $NAME: switched off; exiting"; exit 0; }
  CYC_ELIGIBLE=0; CYC_HELD=0; CYC_MERGED=0; CYC_OLDEST_HELD=0; BLIND_WHY=""
  cycle; crc=$?
  heartbeat "$crc"
  [ "$ONCE" = 1 ] && exit 0
  sleep "$INTERVAL"
done
