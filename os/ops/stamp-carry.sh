#!/usr/bin/env bash
# stamp-carry.sh (AHMAD-RETRO-1222 #4): carry an APPROVE forward when a PR head moved and the delta touches no risky path.
#   stamp-carry.sh [--apply] <pr> <new-head-sha> [old-approved-sha]
# 1. Reads the PR's trusted verdict with lib/approval-verdict.sh (comments AND formal reviews; the rule and the exact approval
#    format are described there). [old-approved-sha] is only a cross-check: the verdict must name that same sha. It NEVER replaces the lookup.
# 2. Lists the files changed old -> new (GitHub compare, renames count under both names) and refuses if any is on
#    lib/risk-paths.list OR on the store's deploy-change-paths.json (money + auth), read live from the store's main.
#   delta clean   -> prints "CARRY-OK <old> -> <new>", exit 0. With --apply it ALSO posts one PR comment
#                    "APPROVE (carried) ..." naming the new head and logs a line.
#   anything else -> prints "CARRY-NO <reason>", exit 1 (ask again). Fails closed: no or unclear verdict, unknown old head,
#                    compare error or >= 300 files, a risky file, a missing path list, an unreadable store list.
# The approved sha must be an ancestor of the new head (compare status "ahead"): a rebase or force-push never carries.
# Dry run by default (no comment).
# Env: STAMP_REPO (default <OS_ORG>/ebda-store), STAMP_POLICY_REPO (default <OS_ORG>/ebda-store), GH_BIN,
#      STAMP_CARRY_LOG (default ~/.claude/logs/stamp-carry.log), STAMP_TRUSTED (comma list; default: policy-get.sh review.trusted).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/risk-paths.sh
. "$HERE/lib/risk-paths.sh" 2>/dev/null || { echo "CARRY-NO risk-paths.sh missing (fail closed)"; exit 1; }
# shellcheck source=lib/approval-verdict.sh
. "$HERE/lib/approval-verdict.sh" 2>/dev/null || { echo "CARRY-NO approval-verdict.sh missing (fail closed)"; exit 1; }
# shellcheck source=lib/os-config.sh
. "$HERE/lib/os-config.sh" 2>/dev/null || { echo "CARRY-NO os-config.sh missing (fail closed)"; exit 1; }
os_config_load
GH="${GH_BIN:-gh}"
R="${STAMP_REPO:-$OS_ORG/ebda-store}"
POLICY_REPO="${STAMP_POLICY_REPO:-$OS_ORG/ebda-store}"
LOG="${STAMP_CARRY_LOG:-$HOME/.claude/logs/stamp-carry.log}"
APPLY=0
[ "${1:-}" = "--apply" ] && { APPLY=1; shift; }
pr="${1:-}"; new="${2:-}"; given="${3:-}"
usage() { echo "usage: stamp-carry.sh [--apply] <pr> <new-head-sha, all 40 characters> [old-approved-sha]" >&2; exit 2; }
case "$pr" in ''|*[!0-9]*) usage ;; esac
case "$new" in *[!0-9a-f]*) usage ;; esac
[ "${#new}" -eq 40 ] || usage
mkdir -p "$(dirname "$LOG")"
log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG"; }
no() { echo "CARRY-NO $1"; log "NO $R#$pr ${new:0:9}: $1"; exit 1; }

# 1. the trusted verdict. This always runs, also when the caller names an old sha.
trusted="${STAMP_TRUSTED:-$(bash "$HERE/policy-get.sh" review.trusted "" 2>/dev/null)}"
case "$trusted" in ''|*[!A-Za-z0-9_,.\[\]-]*) no "no valid review.trusted list in the POLICY block (fail closed)" ;; esac
read_verdict() { # sets $verdict, or refuses
  local said
  said="$("$GH" pr view "$pr" -R "$R" --json comments,reviews 2>/dev/null)" || no "could not read the PR's comments and reviews"
  verdict="$(approval_verdict "$trusted" <<< "$said")" || no "${verdict#NO }"
}
read_verdict
first="$verdict"
short="${verdict#APPROVE }"
old="$("$GH" api "repos/$R/commits/$short" --jq .sha 2>/dev/null)" || no "approved sha $short not found"
case "$old" in ''|*[!0-9a-f]*) no "bad approved sha" ;; esac
case "$old" in "$short"*) ;; *) no "approved sha $short resolved to another commit" ;; esac
[ "${#old}" -eq 40 ] || no "bad approved sha"
[ -z "$given" ] || [ "$given" = "$old" ] || no "the trusted APPROVE names ${old:0:9}, not the given sha ${given:0:9}"
[ "$old" != "$new" ] || no "approved head equals the new head (nothing to carry)"

# 2. the delta. One compare answer for status, count and names. The approved sha must be an ancestor of the new head
# (status ahead); diverged (rebase, force-push) or behind does not carry. No file list in the answer is an error, not "no files".
cmp="$("$GH" api "repos/$R/compare/$old...$new" --jq '{status, files: [.files[] | {filename, previous_filename}]}' 2>/dev/null)" || no "compare $old...$new failed"
cstatus="$(jq -r '.status // empty' <<< "$cmp" 2>/dev/null)"
[ "$cstatus" = "ahead" ] || no "approved sha is not an ancestor of the new head (compare status: ${cstatus:-?})"
n="$(jq -r '.files | length' <<< "$cmp" 2>/dev/null)" || no "compare $old...$new is unreadable"
[ "${n:-300}" -lt 300 ] 2>/dev/null || no "delta has $n files (>= 300, list may be cut)"
files="$(jq -r '[.files[] | .filename, (.previous_filename // empty)]
  | if any(test("[[:cntrl:]]")) then error("control character in a file name") else .[] end' <<< "$cmp" 2>/dev/null)" || no "the delta's file names are unreadable"

hits="$(risk_paths_filter <<< "$files" | head -5 | tr '\n' ' ')"
[ -z "$hits" ] || no "delta touches risky path(s): $hits"
policy="$("$GH" api -H 'Accept: application/vnd.github.raw+json' "repos/$POLICY_REPO/contents/scripts/ci/deploy-change-paths.json?ref=main" 2>/dev/null)" \
  || no "could not read the store's deploy-change-paths.json (fail closed)"
hits="$(risk_policy_filter "$policy" <<< "$files")" || no "the store's deploy-change-paths.json is not usable (fail closed)"
[ -z "$hits" ] || no "delta touches risky path(s) on the store list: $(head -5 <<< "$hits" | tr '\n' ' ')"

# 3. the calls above took time: read the verdict again right before acting on it
read_verdict
[ "$verdict" = "$first" ] || no "the verdict changed while the delta was being checked"

# no audit line, no carry
log "OK $R#$pr ${old:0:9} -> ${new:0:9} ($n files, none risky) apply=$APPLY" || { echo "CARRY-NO could not write the audit log $LOG (fail closed)"; exit 1; }
if [ "$APPLY" = 1 ]; then
  "$GH" pr comment "$pr" -R "$R" --body "APPROVE (carried) head=$new

Evidence:
- carried-from: $old
- files: $n" >/dev/null 2>&1 || no "could not post the carry comment"
  log "POSTED $R#$pr ${new:0:9}" || { echo "CARRY-UNLOGGED the carry comment was posted but the audit log $LOG could not record it"; exit 1; }
fi
echo "CARRY-OK ${old:0:9} -> ${new:0:9} ($n files, none risky)$([ "$APPLY" = 1 ] || echo ' [dry run, no comment posted]')"
