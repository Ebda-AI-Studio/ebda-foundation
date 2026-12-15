#!/usr/bin/env bash
# The last check of a `drain.sh --reviewed-only` merge (the drain hands it to the gate as MERGE_GATE_MERGE_CMD). The gate polls for a minute or more after the
# drain's own look at the PR, so everything is read AGAIN here, directly before the repo's own merge step, and anything but a clean answer refuses:
#   - the drain's stop files (<name>.stop, the global stop file) and its switch (<name>.enabled): `/fallback off` must win over a gate that is still polling
#   - the PR itself: open, not a draft, into the expected base, exactly the head the review was for, no `hold`, the review labels still there
#   - controller/review = success on that exact head, by an allowed account, with session=<id>
# It never merges anything itself. When every check passed it runs the REPO'S OWN gate once more (one poll, MERGE_GATE_MERGE_CMD unset), and that gate's
# normal final step does the pinned merge (the Store's gate queues it). The only part still running after `/fallback off` is that hand-over: seconds, never a poll.
#   reviewed-merge.sh <owner/repo> <pr> <head-sha> <allowed,accounts> <checkout> <gate>
#   env set by drain.sh: DRAIN_NAME DRAIN_STATE_DIR DRAIN_GLOBAL_STOP (all three needed: unknown stop files = refuse); DRAIN_BASE (default main)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="${1:?}"; pr="${2:?}"; sha="${3:?}"; creators="${4:-}"; dir="${5:?}"; gate="${6:?}"
name="${DRAIN_NAME:-}"; sd="${DRAIN_STATE_DIR:-}"; gstop="${DRAIN_GLOBAL_STOP:-}"; base="${DRAIN_BASE:-main}"
refuse() { echo "reviewed-merge: REFUSED PR $pr: $1" >&2; exit 1; }
[ -z "${REVIEWED_MERGE_ACTIVE:-}" ] || refuse "called from inside its own hand-over"
check_stops() {
  [ -n "$name" ] && [ -n "$sd" ] && [ -n "$gstop" ] || refuse "the drain's stop files are not known"
  [ ! -f "$sd/$name.stop" ] || refuse "the stop file $sd/$name.stop is present"
  [ ! -f "$gstop" ] || refuse "the global stop file is present"
  [ -f "$sd/$name.enabled" ] || refuse "the drain is switched off"
}
tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
gh pr view "$pr" --repo "$repo" --json state,isDraft,baseRefName,headRefOid,labels > "$tmp" 2>/dev/null || refuse "the PR could not be read just before the merge"
v="$(python3 -I "$HERE/drain_eligible.py" --mode premerge --sha "$sha" --base "$base" < "$tmp" 2>/dev/null)"
[ "$v" = ok ] || refuse "${v#refuse: }"
gh api "repos/$repo/commits/$sha/statuses" --paginate > "$tmp" 2>/dev/null || refuse "the review could not be read just before the merge"
v="$(python3 -I "$HERE/drain_eligible.py" --mode review --creators "$creators" --file "$tmp" 2>/dev/null)"
[ "$v" = ok ] || refuse "no valid review on $sha just before the merge (${v:-unreadable})"
[ -f "$gate" ] || refuse "the repo's gate $gate is missing"
check_stops   # the local files LAST: they are instant, and the newest word wins
cd "$dir" || refuse "the checkout $dir is gone"
export REVIEWED_MERGE_ACTIVE=1
env -u MERGE_GATE_MERGE_CMD "$gate" "$pr" "$sha" --repo "$repo" --polls 1 --interval 0 --max-wait-min 0
exit $?
