#!/usr/bin/env bash
# handoff-lint.sh - lint a session handoff file (canon M08, D02-006). Usage: handoff-lint.sh [<handoff.md>]   (default: this session's `handoff.sh path`)
# A handoff is only useful to the next session if it is complete. Fails (exit 1, one line per problem) unless the file has:
#   - the 5 sections: ## Goal, ## Current state, ## Done, ## In progress, ## Left to do  (each with real content, not the template comment)
#   - four labelled fields anywhere in the file (a `Label: value` line, `- ` / `**` decoration allowed):
#       Queue state:      merge-queue / drain state, or `none`
#       Running agents:   the agents still running (id + role), or `none`
#       Detached loops:   every nohup/background loop WITH its stop file (`stop: <path>`), or `none`
#       Next action:      the ONE next step the next session takes
#   - a Detached loops value that is not `none` must name a stop file for it (`stop file:` / `stop:` followed by a path): a loop with no way to stop it outlives its session.
# Exit 0 clean, 1 problems, 2 unusable input (missing file / no path). Not installed anywhere by this repo: wire it into the Stop hook per machine (os/standard/session-handoff.md).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
f="${1:-}"
if [ -z "$f" ]; then f="$(bash "$HERE/handoff.sh" path 2>/dev/null)"; fi
[ -n "$f" ] && [ -f "$f" ] || { echo "handoff-lint: no handoff file (${f:-no path})" >&2; exit 2; }

bad=0
say() { echo "handoff-lint: $1"; bad=1; }

# body of `## <name>` up to the next heading, HTML comments and blank lines removed
section() {
  awk -v want="$1" '
    BEGIN { IGNORECASE = 1; on = 0 }
    /^##[[:space:]]/ { h = $0; sub(/^##[[:space:]]+/, "", h); sub(/[[:space:]]+$/, "", h); on = (tolower(h) == tolower(want)); next }
    on { print }
  ' "$f" | sed -e 's/<!--.*-->//g' | awk 'BEGIN{c=0} /<!--/{c=1} c==0{print} /-->/{c=0}' | grep -Ev '^[[:space:]]*$' || true
}
for s in "Goal" "Current state" "Done" "In progress" "Left to do"; do
  if ! grep -Eiq "^##[[:space:]]+${s}[[:space:]]*$" "$f"; then say "missing section \"## $s\""; continue; fi
  [ -n "$(section "$s")" ] || say "section \"## $s\" is empty (write \"Nothing\" only if true)"
done

# first non-placeholder value of a `Label: value` line (decoration stripped); empty when absent or a placeholder
field() {
  sed -nE "s/^[[:space:]]*([-*][[:space:]]+)?(\*\*)?$1(\*\*)?[[:space:]]*:(\*\*)?[[:space:]]*(.*)$/\5/Ip" "$f" | sed -E 's/[[:space:]]+$//' \
    | grep -Eiv '^(tbd|todo|\.\.\.|-|<[^>]*>)?$' | head -1 || true
}
for l in "Queue state" "Running agents" "Detached loops" "Next action"; do
  v="$(field "$l")"
  [ -n "$v" ] || say "missing or empty field \"$l:\" (write \"none\" if there is none)"
done
loops="$(field "Detached loops")"
if [ -n "$loops" ] && ! grep -Eiq '^(none|no detached loops?)\.?$' <<<"$loops"; then
  grep -Eiq 'stop([ -]?file)?[[:space:]]*[:=][[:space:]]*[~/.$A-Za-z0-9]' <<<"$loops" || say "Detached loops lists a loop with no stop file (\"stop: <path>\"): a loop nobody can stop outlives its session"
fi
[ "$bad" -eq 0 ] && echo "handoff-lint: ok ($f)"
exit "$bad"
