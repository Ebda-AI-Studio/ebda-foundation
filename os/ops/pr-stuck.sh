#!/usr/bin/env bash
# pr-stuck.sh <owner/repo>...: open PRs that stand still without turning red. Read only; prints two lines for cycle-status.sh:
#   conflicts with main (GitHub starts no CI): store #1622 #1647, not known #1640 · foundation none
#   no CI run after 10 min: store #1647 · foundation none
# GitHub starts no pull_request workflow on a PR that conflicts with main and says so nowhere (#1647, #1622, #1654 on 2026-12-21).
# CodeQL still runs there, so only a run of the workflow named "CI" ("ci" in ebda-whatsapp) counts as a CI run.
# One GraphQL call per repo. `mergeable` is UNKNOWN until GitHub has worked it out (every merge to main resets it), so an answer with
# an UNKNOWN is asked once more after a few seconds. What stays UNKNOWN, unreadable or cut is printed as "not known", never as "none".
# The 10 minutes count from the later of the head's commit time and the PR's opening (GitHub gives no push time).
# Env: GH_BIN, PR_STUCK_WAIT (seconds before the second question, default 5), PR_STUCK_NOW (ISO time, for the test).
# Test: os/ops/tests/pr-stuck.test.sh
set -uo pipefail
GH="${GH_BIN:-gh}"
[ $# -gt 0 ] || { echo "usage: pr-stuck.sh <owner/repo>..." >&2; exit 2; }
ask() {
  "$GH" api graphql -f owner="${1%%/*}" -f name="${1#*/}" -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){
    pullRequests(states:OPEN,first:100){totalCount nodes{number mergeable createdAt
      commits(last:1){nodes{commit{committedDate checkSuites(first:50){totalCount nodes{workflowRun{workflow{name}}}}}}}}}}}' 2>/dev/null
}
unknown() { jq -e 'any(.data.repository.pullRequests.nodes[]; .mergeable != "MERGEABLE" and .mergeable != "CONFLICTING")' <<< "$1" >/dev/null 2>&1; }
conflicts=""; norun=""
for r in "$@"; do
  short="${r#*/}"; short="${short#ebda-}"
  a="$(ask "$r")" || a=""
  if unknown "$a"; then
    sleep "${PR_STUCK_WAIT:-5}"
    b="$(ask "$r")" && jq -e '.data.repository.pullRequests.nodes | type == "array"' <<< "$b" >/dev/null 2>&1 && a="$b"
  fi
  lines="$(jq -r --arg now "${PR_STUCK_NOW:-}" '
    def show($yes; $maybe; $more): (if $yes == [] then "none" else ($yes | sort | map("#\(.)") | join(" ")) end)
      + (if $maybe == [] then "" else ", not known " + ($maybe | sort | map("#\(.)") | join(" ")) end)
      + (if $more > 0 then ", not known: \($more) more PRs" else "" end);
    (if $now == "" then now else ($now | fromdateiso8601) end) as $t
    | .data.repository.pullRequests | (.totalCount - (.nodes | length)) as $more
    | [.nodes[] | .createdAt as $opened | .commits.nodes[0].commit as $c
       | {n: .number, m: .mergeable, late: (($t - ([$c.committedDate, $opened] | map(fromdateiso8601) | max)) >= 600),
          ci: any($c.checkSuites.nodes[]; (.workflowRun.workflow.name // "" | ascii_downcase) == "ci"), cut: ($c.checkSuites.totalCount > ($c.checkSuites.nodes | length))}] as $p
    | show([$p[] | select(.m == "CONFLICTING") | .n]; [$p[] | select(.m != "CONFLICTING" and .m != "MERGEABLE") | .n]; $more),
      show([$p[] | select(.late and (.ci | not) and (.cut | not)) | .n]; [$p[] | select(.late and (.ci | not) and .cut) | .n]; $more)' <<< "$a" 2>/dev/null)" || lines=""
  [ -n "$lines" ] || lines=$'not known (GitHub gave no usable answer)\nnot known (GitHub gave no usable answer)'
  conflicts="$conflicts$short ${lines%%$'\n'*} · "; norun="$norun$short ${lines#*$'\n'} · "
done
echo "conflicts with main (GitHub starts no CI): ${conflicts% · }"
echo "no CI run after 10 min: ${norun% · }"
