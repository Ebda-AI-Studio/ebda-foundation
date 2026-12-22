#!/usr/bin/env bash
# cycle-status.sh (AHMAD-RETRO-1222 #5 + #10): the ONE status block the controller prints every cycle.
#   cycle-status.sh [--telegram] [--no-net] [--session df18deab] [--handoff FILE]
# Prints: register open-row counts (register-count.py) · register DRIFT (register-pr-truth, runs inside register-count.py)
#         · merge-queue entries · open PRs red/green/pending per repo · CI runs of dead commits (ci-dead-runs.sh)
#         · PRs that conflict with main or have no CI run (pr-stuck.sh) · running agents (controller handoff "In progress")
#         · liveness (heartbeats: SILENT / IDLE lanes) · waiting on Ahmad (needs-ahmad PRs, pending approvals via ap.py, handoff items).
# --telegram  also sends the block through notify.sh (one message; agents report only at milestones, this is the cycle report).
# --no-net    skip every gh / register call (offline: only handoff, heartbeats, approvals queue).
# Anything that could not be read is printed as "not known", never as clean or 0.
# Exit: 1 = register drift (a row says OPEN-PR/IN PR but the PR is merged/closed, or an open PR has no row), or drift not known;
#       also 1 when any reader failed (a line says "not known"); 3 = no drift but a liveness alarm; 0 = clean. It writes nothing except the optional Telegram message.
# Env: STATUS_REPOS (default "Ebda-AI-Studio/ebda-store Ebda-AI-Studio/ebda-foundation"), REGISTER_COUNT_BIN, GH_BIN, NOTIFY_BIN,
#      CONTROLLER_HANDOFF, CTRL_SESSION (default df18deab), REGISTER_FILE (for the merged-but-unproven line).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GH="${GH_BIN:-gh}"
TG=0; NET=1; sess="${CTRL_SESSION:-df18deab}"; handoff="${CONTROLLER_HANDOFF:-}"
while [ $# -gt 0 ]; do
  case "$1" in --telegram) TG=1; shift ;; --no-net) NET=0; shift ;; --session) sess="$2"; shift 2 ;; --handoff) handoff="$2"; shift 2 ;;
    *) echo "unknown arg $1" >&2; exit 2 ;; esac
done
# shellcheck source=lib/os-config.sh
. "$HERE/lib/os-config.sh" && os_config_load
REPOS="${STATUS_REPOS:-$OS_ORG/ebda-store $OS_REPO_SLUG}"
REGCNT="${REGISTER_COUNT_BIN:-$HERE/register-count.py}"
if [ -z "$handoff" ]; then
  handoff="$(ls -t "$HOME/.claude/handoff/$sess"-????-????-????-????????????.md 2>/dev/null | head -1 || true)"
fi
out=""; drift=0
add() { out="$out$*"$'\n'; }
indent() { sed 's/^/  /'; }
add "cycle status $(date -u +%Y-%m-%dT%H:%MZ)"

# 1. register + drift
if [ "$NET" = 1 ]; then
  reg="$(timeout 150 python3 -I "$REGCNT" 2>&1)"; regrc=$?
  line_of() { grep -m1 "$1" <<< "$reg" | cut -c1-260; }
  opened="$(line_of '^STORE + shared')"; totals="$(line_of '^TOTAL')"; rows="$(line_of '^OPEN-PR/IN PR rows')"; norow="$(line_of '^open PRs with no register row')"
  add "register open (store+shared): $(sed 's/^[^:]*: //' <<< "${opened:-not known}")"
  add "register totals: ${totals:-not known}"
  # "none" and DRIFT are findings of a check that ran to its end: both counts and the PR check's own lines are there and the exit
  # code fits (0 clean, 3 drift). Everything else (counter missing, crash, timeout, no network) is not known, and exits 1 like drift.
  if [ -z "$opened" ] || [ -z "$totals" ] || [ -z "$rows" ] || [ -z "$norow" ]; then drift=2
  elif [ "$regrc" -eq 0 ] && ! grep -q 'REGISTER PR DRIFT' <<< "$reg"; then add "drift: none"
  elif [ "$regrc" -eq 3 ] && grep -q 'REGISTER PR DRIFT' <<< "$reg"; then
    drift=1
    add "DRIFT: $rows"
    add "DRIFT: $norow"
    add "DRIFT: fix the rows (register-pr-truth.py --rows)"
  else drift=2; fi
  [ "$drift" -ne 2 ] || add "drift: not known (the register check did not finish: $(basename "$REGCNT") rc=$regrc$([ -f "$REGCNT" ] || echo ', file not found'))"
else add "register: skipped (--no-net)"; fi

# merged but not proven live: the verifier's queue (LEARN-1222). A local file, so it is read with --no-net too.
regfile="${REGISTER_FILE:-$OS_PROJECTS_DIR/$OS_ORG/business/ebda/EBDA-PROGRAM-REGISTER.md}"
unproven="$(python3 -I "$HERE/unproven-rows.py" "$regfile" 2>/dev/null || true)"
add "${unproven:-merged but unproven: not known (unproven-rows.py did not run)}"

# 2. merge queue + 3. open PRs red/green/pending
needs_ahmad=0; na_known=1
if [ "$NET" = 1 ]; then
  q=""; p=""
  for r in $REPOS; do
    short="${r#*/}"; owner="${r%%/*}"
    n="$("$GH" api graphql -f query="query{repository(owner:\"$owner\",name:\"$short\"){mergeQueue(branch:\"main\"){entries(first:1){totalCount}}}}" --jq '.data.repository.mergeQueue.entries.totalCount // 0' 2>/dev/null || echo 'not known')"
    q="$q${short#ebda-} ${n:-not known} · "
    j="$("$GH" pr list -R "$r" --state open --limit 300 --json number,isDraft,labels,statusCheckRollup 2>/dev/null)" || { p="$p${short#ebda-}: not known · "; na_known=0; continue; }
    line="$(printf '%s' "$j" | jq -r '
      def bad: (.conclusion // .state // "") | test("FAILURE|ERROR|TIMED_OUT|STARTUP_FAILURE|ACTION_REQUIRED");
      def good: (.conclusion // .state // "") | test("^(SUCCESS|NEUTRAL|SKIPPED)$");
      def passed: (.conclusion // .state // "") == "SUCCESS";
      def real: select(((.name // .context // "") | test("deploy-change label")) | not);
      # M03: green needs at least one real check that succeeded and none that did not pass. Zero checks, or only skipped ones, is its own bucket, never green;
      # anything neither red nor passed (running, cancelled, unknown) is pending.
      [.[] | . as $p | [($p.statusCheckRollup // [])[] | real] as $c
         | {draft: $p.isDraft, na: (([$p.labels[].name] | index("needs-ahmad")) != null),
            k: (if ($c | length) == 0 then "none" elif any($c[]; bad) then "red" elif all($c[]; good) then (if any($c[]; passed) then "green" else "none" end) else "pending" end)}] as $a
      | def cnt(k): [$a[] | select(.k == k)] | length;
        [($a|length), cnt("red"), cnt("green"), cnt("pending"), cnt("none"), ([$a[]|select(.draft)]|length), ([$a[]|select(.na)]|length)] | @tsv' 2>/dev/null)"
    IFS=$'\t' read -r tot red grn pen non drf na <<< "$line"
    p="$p${short#ebda-}: ${tot:-not known} open · red ${red:-?} · green ${grn:-?} · pending ${pen:-?} · no checks ${non:-?} · draft ${drf:-?} · "
    [ -n "$na" ] || na_known=0
    needs_ahmad=$((needs_ahmad + ${na:-0}))
  done
  add "merge queue entries: ${q% · }"
  add "open PRs: ${p% · }"
  # runs of closed or folded PRs block the merge queue; clear them with ci-dead-runs.sh <repo> --apply
  for r in $REPOS; do
    short="${r#*/}"
    dead="$(GH_BIN="$GH" bash "${DEAD_RUNS_BIN:-$HERE/ci-dead-runs.sh}" "$r" 2>/dev/null | grep '^dry run:')" || dead="not known"
    add "dead CI runs: ${short#ebda-}: $dead"
  done
  # PRs that stand still without turning red
  # shellcheck disable=SC2086
  add "$(GH_BIN="$GH" bash "${PR_STUCK_BIN:-$HERE/pr-stuck.sh}" $REPOS 2>/dev/null || echo "conflicts with main / no CI run: not known (pr-stuck.sh failed)")"
else add "merge queue / open PRs: skipped (--no-net)"; na_known=0; fi

# 4. running agents (controller handoff "In progress") + handoff items waiting on Ahmad
hn=0; na_lines=""
if [ -n "$handoff" ] && [ -f "$handoff" ]; then
  agents="$(awk '/^## /{s=($0 ~ /^## In progress/)} s && /^- /{print}' "$handoff")"
  na_lines="$(awk '/^## /{s=($0 ~ /^## Left to do/)} s && /^- /{print}' "$handoff" | grep -iE 'Ahmad|needs-ahmad|ping' || true)"
  cnt="$(printf '%s\n' "$agents" | grep -c . || true)"
  add "running agents (handoff $(basename "$handoff")): $cnt"
  [ -n "$agents" ] && out="$out$(printf '%s\n' "$agents" | head -8 | tr -d '*' | cut -c1-110 | indent)"$'\n'
  hn="$(printf '%s\n' "$na_lines" | grep -c . || true)"
else add "running agents: no controller handoff found (--handoff FILE)"; fi

# 5. liveness
live="$(bash "$HERE/liveness-check.sh" --session "$sess" 2>&1)"; liverc=$?
add "liveness: $(printf '%s\n' "$live" | head -1)"
[ "$liverc" -ne 0 ] && out="$out$(printf '%s\n' "$live" | tail -n +2 | indent)"$'\n'

# 6. waiting on Ahmad
apn="$(python3 -I "$HERE/ap.py" 2>/dev/null | sed -n '1s/^ap: \([0-9]*\) pending.*/\1/p')"
least=""; { [ "$na_known" = 1 ] && [ -n "$apn" ]; } || least="at least "
sum=$((needs_ahmad + ${apn:-0} + hn))
[ "$na_known" = 1 ] || needs_ahmad="not known"
[ "$NET" = 1 ] || needs_ahmad="skipped (--no-net)"
add "waiting on Ahmad: $least$sum (needs-ahmad PRs $needs_ahmad · approvals via ap ${apn:-not known} · handoff items $hn)"
[ -n "$na_lines" ] && out="$out$(printf '%s\n' "$na_lines" | head -4 | tr -d '*' | cut -c1-120 | indent)"$'\n'

printf '%s' "$out"
# a reader that failed says "not known" on its own (unindented) line: the run is then incomplete and may not exit clean
incomplete=0; grep -q '^[^ ].*not known' <<< "$out" && incomplete=1
if [ "$TG" = 1 ]; then
  nb="${NOTIFY_BIN:-$HERE/notify.sh}"
  title="Cycle status"; [ "$drift" -eq 1 ] && title="Cycle status (REGISTER DRIFT)"; [ "$drift" -eq 2 ] && title="Cycle status (register not known)"
  [ "$drift" -ne 0 ] || [ "$incomplete" = 0 ] || title="Cycle status (not complete)"
  printf '%s' "$out" | "$nb" --silent "$title" >/dev/null 2>&1 || echo "telegram: notify failed" >&2
fi
{ [ "$drift" -ne 0 ] || [ "$incomplete" = 1 ]; } && exit 1
[ "$liverc" -ne 0 ] && exit 3
exit 0
