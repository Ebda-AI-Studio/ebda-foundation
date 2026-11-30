#!/usr/bin/env bash
# admin-bypass-watch.sh - every ruleset bypass (OrganizationAdmin admin merge / push) is logged and alerted the same hour (canon D07-002, Decision 29).
# Source: GET repos/{owner}/{repo}/rulesets/rule-suites?rule_suite_result=bypass (works on the Free org: no audit-log plan needed).
# Repos: ADMIN_BYPASS_REPOS (space separated owner/name), else every repo of ADMIN_BYPASS_ORG (default: the org of OS_REPO_SLUG).
# State: $OS_STATE_DIR/admin-bypass/seen (rule-suite ids already handled) and log.tsv (append-only ledger of every bypass seen).
# An id is recorded (seen + ledger) only AFTER notify.sh succeeded; a failed alert is retried on the next run.
# First run (no state yet) records the existing week WITHOUT alerting so old merges do not page; ADMIN_BYPASS_ALERT_FIRST=1 alerts them.
# Exit 0 clean/handled, 1 when the API could not be read for any repo (one "blind" alert per day).
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/os-state.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-state.sh" 2>/dev/null || true
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

ORG="${ADMIN_BYPASS_ORG:-${OS_REPO_SLUG%%/*}}"
STATE="${OS_STATE_DIR:-$HOME/.whisky-os-state}/admin-bypass"; mkdir -p "$STATE"
SEEN="$STATE/seen"; LEDGER="$STATE/log.tsv"
first=0; [ -f "$SEEN" ] || first=1

if [ -n "${ADMIN_BYPASS_REPOS:-}" ]; then repos="$ADMIN_BYPASS_REPOS"
else repos="$(gh repo list "$ORG" --limit 200 --json nameWithOwner -q '.[].nameWithOwner' 2>/dev/null)"; fi
blind=0
if [ -z "$repos" ]; then echo "admin-bypass-watch: no repos listed for $ORG (gh unauthenticated or offline)" >&2; blind=1; fi

new_lines=""; errs=0; pend_ids=""; pend_ledger=""
for r in $repos; do
  json="$(gh api "repos/$r/rulesets/rule-suites?rule_suite_result=bypass&time_period=week&per_page=100" 2>/dev/null)" || { errs=$((errs+1)); echo "admin-bypass-watch: cannot read rule-suites for $r" >&2; continue; }
  rows="$(printf '%s' "$json" | python3 -c '
import json,sys
for s in json.load(sys.stdin):
    f=lambda k: str(s.get(k,"")).replace("\t"," ")
    print("\t".join([f("id"),f("pushed_at"),f("actor_name"),f("ref"),f("after_sha")[:10]]))' 2>/dev/null)" || { errs=$((errs+1)); echo "admin-bypass-watch: unparseable rule-suites for $r" >&2; continue; }
  while IFS=$'\t' read -r id at actor ref sha; do
    [ -n "$id" ] || continue
    [ -f "$SEEN" ] && grep -qxF "$r#$id" "$SEEN" && continue
    # NOT recorded yet: an id is marked SEEN only after the alert was delivered (a failed notify must be retried next run)
    pend_ids="$pend_ids$r#$id"$'\n'; pend_ledger="$pend_ledger$(printf '%s\t%s\t%s\t%s\t%s\t%s' "$r" "$id" "$at" "$actor" "$ref" "$sha")"$'\n'
    new_lines="$new_lines$r: $actor bypassed on ${ref#refs/heads/} ($sha) at $at"$'\n'
  done <<< "$rows"
done
[ "$errs" = 0 ] && [ "$blind" = 0 ] && touch "$SEEN"

rc=0; commit=0
if [ -n "$new_lines" ]; then
  count="$(printf '%s' "$new_lines" | grep -c .)"
  if [ "$first" = 1 ] && [ "${ADMIN_BYPASS_ALERT_FIRST:-0}" != 1 ]; then
    echo "admin-bypass-watch: first run, recorded $count existing bypass(es) without alerting"
    commit=1
  else
    echo "admin-bypass-watch: $count new bypass(es)"; printf '%s' "$new_lines"
    if "$HERE/notify.sh" "Admin bypass used ($count)" "$new_lines" "Canon D07-002: confirm each was an emergency. Ledger: $LEDGER"; then commit=1
    else rc=1; echo "admin-bypass-watch: notify failed; the $count bypass(es) stay unseen and are retried next run" >&2; fi
    command -v emit_event >/dev/null 2>&1 && emit_event "admin-bypass" "high" "$count ruleset bypass(es) in $ORG"
  fi
else
  echo "admin-bypass-watch: no new bypass"
fi
if [ "$commit" = 1 ]; then printf '%s' "$pend_ids" >> "$SEEN"; printf '%s' "$pend_ledger" >> "$LEDGER"; fi
if [ "$blind" = 1 ] || [ "$errs" -gt 0 ]; then
  rc=1; stamp="$STATE/blind-$(date +%Y-%m-%d)"
  if [ ! -f "$stamp" ]; then
    if "$HERE/notify.sh" "Admin-bypass watch is blind" "gh could not read rule-suites for $errs repo(s) (or list repos). A bypass would go unseen until this is fixed."; then : > "$stamp"; fi
  fi
fi
command -v write_status >/dev/null 2>&1 && write_status "admin-bypass-watch" "$([ "$rc" = 0 ] && echo true || echo warn)" "scan done (errors=$errs)"
exit "$rc"
