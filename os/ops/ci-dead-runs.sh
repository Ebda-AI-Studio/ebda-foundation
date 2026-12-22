#!/usr/bin/env bash
# ci-dead-runs.sh (CI-DEAD-RUNS-1222): cancel waiting CI runs whose commit is no longer the head of any open PR.
# Why: closing or folding a PR does not stop its runs. On 2026-12-22, 79 of 155 waiting runs were for dead heads and the
# merge queue sat behind them for 80+ minutes.
# Usage: ci-dead-runs.sh <owner/repo> [--apply]     dry run by default. REST only. Run after every fold and each cycle.
# Touches ONLY pull_request runs and AI-review workflow_run runs that name a 40-char sha. Never push, merge_group, schedule,
# dynamic or deploy runs. Any failed read, or an empty open-PR list, cancels nothing (exit 2).
# GitHub can accept a cancel and still leave the run open: a job with `if: always()` outlives it, waits for a runner and holds the
# PR's concurrency group (2026-12-21, "Merge queue gate"). After --apply every dead run is read again for up to DEAD_RUNS_WAIT seconds
# (default 60); one that is still open, or cannot be read, is printed as STILL OPEN with its open jobs, exit 3. It is only reported:
# this script never force-cancels.
set -euo pipefail
GH="${GH_BIN:-gh}"
repo="${1:?usage: ci-dead-runs.sh <owner/repo> [--apply]}"
apply=0; [ "${2:-}" = "--apply" ] && apply=1
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

fail() { echo "ci-dead-runs: $1; nothing cancelled" >&2; exit 2; }

# Runs first, open heads second: a push in between makes a run look live, never dead.
for st in queued pending in_progress; do
  "$GH" api --paginate "repos/$repo/actions/runs?status=$st&per_page=100" \
    --jq '.workflow_runs[] | {id, event, name, title: (.display_title // ""), sha: .head_sha, branch: .head_branch}' \
    >> "$tmp/runs" 2>/dev/null || fail "could not list $st runs"
done
"$GH" api --paginate "repos/$repo/pulls?state=open&per_page=100" --jq '.[].head.sha' > "$tmp/heads" 2>/dev/null \
  || fail "could not list open PRs"
[ -s "$tmp/heads" ] || fail "the open-PR list is empty"

# An AI review runs on main's commit (workflow_run), so the reviewed commit is only in its title, set by the default branch:
# exactly "AI review <this repo> <sha>". Any other title is never dead.
jq -rs --rawfile heads "$tmp/heads" --arg repo "$repo" '
  ($heads | split("\n") | map(select(length == 40))) as $open
  | ($repo | ascii_downcase) as $repo
  | unique_by(.id)[]
  | . + {target: (if .event == "pull_request" then .sha
                  elif .event == "workflow_run"
                    then (.title | split(" ")) as $w
                      | if ($w | length) == 4 and $w[0] == "AI" and $w[1] == "review" and ($w[2] | ascii_downcase) == $repo
                          and ($w[3] | test("^[0-9a-f]{40}$")) then $w[3] else null end
                  else null end)}
  | select(.target != null)
  | select(.target as $t | $open | index($t) | not)
  | [.id, .event, .target[0:10], .branch, .name[0:30]] | @tsv' "$tmp/runs" > "$tmp/dead"

n="$(wc -l < "$tmp/dead" | tr -d ' ')"
total="$(wc -l < "$tmp/runs" | tr -d ' ')"
cat "$tmp/dead"
if [ "$apply" = 0 ]; then echo "dry run: $n dead of $total waiting runs in $repo"; exit 0; fi

ok=0; missed=0
while IFS=$'\t' read -r id _; do
  if "$GH" api -X POST "repos/$repo/actions/runs/$id/cancel" --silent >/dev/null 2>&1; then ok=$((ok + 1)); else missed=$((missed + 1)); fi
done < "$tmp/dead"
echo "cancelled $ok of $n dead runs in $repo ($missed refused: usually already finished)"

# Refused runs are read again too: "refused" is only usually "finished".
wait_s="${DEAD_RUNS_WAIT:-60}"; step="${DEAD_RUNS_STEP:-10}"; waited=0
cp "$tmp/dead" "$tmp/open"
while [ -s "$tmp/open" ]; do
  : > "$tmp/still"
  while IFS= read -r line; do
    st="$("$GH" api "repos/$repo/actions/runs/${line%%$'\t'*}" --jq .status 2>/dev/null </dev/null)" || st=""
    [ "$st" = completed ] || printf '%s\n' "$line" >> "$tmp/still"
  done < "$tmp/open"
  mv "$tmp/still" "$tmp/open"
  if [ ! -s "$tmp/open" ] || [ "$waited" -ge "$wait_s" ]; then break; fi
  sleep "$step"; waited=$((waited + step))
done
[ -s "$tmp/open" ] || exit 0
while IFS=$'\t' read -r id _ sha branch _; do
  jobs="$("$GH" api "repos/$repo/actions/runs/$id/jobs?per_page=100" \
    --jq '[.jobs[] | select(.status != "completed") | .name] | join(", ")' 2>/dev/null </dev/null)" || jobs="unreadable"
  echo "STILL OPEN after a cancel: run $id ($branch $sha), open jobs: ${jobs:-none listed}"
done < "$tmp/open"
echo "not force-cancelled: a person decides (gh api -X POST repos/$repo/actions/runs/<id>/force-cancel)"
exit 3
