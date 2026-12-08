#!/usr/bin/env bash
# The last step of a `drain.sh --reviewed-only` merge (the drain passes it to the gate as MERGE_GATE_MERGE_CMD): read controller/review on the exact head
# ONCE MORE, then merge. The gate polls for a minute or more after the drain's own check, and a "no" posted in that time must win.
#   reviewed-merge.sh <owner/repo> <pr> <head-sha> <allowed,accounts> <has-merge-queue 0|1> <checkout>
# Anything but a valid review = exit 1, nothing merged. With a merge queue the repo's own scripts/ci/merge-queue-enqueue.sh does the merge (missing =
# refused); without one it is the gate's own pinned squash merge.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${1:?}"; pr="${2:?}"; sha="${3:?}"; creators="${4:-}"; queue="${5:?}"; dir="${6:?}"
st="$(mktemp)"; trap 'rm -f "$st"' EXIT
gh api "repos/$repo/commits/$sha/statuses" --paginate > "$st" 2>/dev/null || { echo "reviewed-merge: REFUSED PR $pr: the review could not be read just before the merge" >&2; exit 1; }
v="$(python3 -I "$HERE/drain_eligible.py" --mode review --creators "$creators" --file "$st" 2>/dev/null)"
[ "$v" = ok ] || { echo "reviewed-merge: REFUSED PR $pr: no valid review on $sha just before the merge (${v:-unreadable})" >&2; exit 1; }
if [ "$queue" = 0 ]; then gh pr merge "$pr" --repo "$repo" --squash --delete-branch --match-head-commit "$sha"; exit $?; fi
[ -f "$dir/scripts/ci/merge-queue-enqueue.sh" ] || { echo "reviewed-merge: REFUSED PR $pr: $repo has a merge queue but no scripts/ci/merge-queue-enqueue.sh" >&2; exit 1; }
bash "$dir/scripts/ci/merge-queue-enqueue.sh" "$repo" "$pr" "$sha"
