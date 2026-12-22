#!/usr/bin/env bash
# Reap the orphaned Agent SDK `claude` children that the security-guidance plugin's review hook leaves behind.
#
# WHY (2026-12-21): 28 `.../claude_agent_sdk/_bundled/claude` processes with the system prompt "senior application-security engineer
# performing a deep security review" sat under launchd (ppid 1) for 30-120 min, about 3.5 GB in all. Launcher: the official
# `security-guidance` plugin (hooks/llm.py, `query()` of claude_agent_sdk). The hook ends its review at _RACE_END_S = 570 s and
# Claude Code kills the hook at its 10-minute limit; the child CLI is only stopped by `contextlib.aclosing` or by stdin EOF, and
# neither happens when the hook is killed while the child waits on an API that does not answer. The child is then re-parented to
# launchd and never exits. The plugin cache is replaced on every plugin update, so the fix lives here, not in the plugin.
#
# A process is reaped only when ALL hold: parent pid is 1, the command is the bundled SDK binary, its command line carries the review
# prompt marker, and it is older than MIN_AGE_MIN (default 20, twice the hook's 10-minute limit: a live review always has a living parent).
#
#   reap-orphan-sdk-claude.sh            dry run: print what would be reaped, kill nothing (default)
#   reap-orphan-sdk-claude.sh --apply    SIGTERM, then SIGKILL after 5 s for the ones still alive
# Env: REAP_MIN_AGE_MIN (20) · REAP_MARKER ("application-security engineer") · tests only: REAP_PS_FILE (a saved `ps` table), REAP_KILL_CMD.
set -uo pipefail
APPLY=0; [ "${1:-}" = "--apply" ] && APPLY=1
MIN_AGE_MIN="${REAP_MIN_AGE_MIN:-20}"
MARKER="${REAP_MARKER:-application-security engineer}"
BIN="claude_agent_sdk/_bundled/claude"
KILL="${REAP_KILL_CMD:-kill}"

table() { if [ -n "${REAP_PS_FILE:-}" ]; then cat "$REAP_PS_FILE"; else ps -axo pid=,ppid=,etime=,command=; fi; }

# etime [[dd-]hh:]mm:ss -> whole minutes
minutes() {
  local t="$1" d=0 h=0 m=0 s=0
  [[ "$t" == *-* ]] && { d="${t%%-*}"; t="${t#*-}"; }
  IFS=: read -r a b c <<<"$t"
  if [ -n "${c:-}" ]; then h=$a; m=$b; s=$c; else m=$a; s=${b:-0}; fi
  echo $(( 10#$d * 1440 + 10#$h * 60 + 10#$m ))
}

pids=()
while read -r pid ppid etime cmd; do
  [ -n "${pid:-}" ] || continue
  [ "$ppid" = "1" ] || continue
  [[ "$cmd" == *"$BIN"* ]] || continue
  [[ "$cmd" == *"$MARKER"* ]] || continue
  age="$(minutes "$etime")"
  [ "$age" -ge "$MIN_AGE_MIN" ] || continue
  echo "orphan: pid=$pid age=${age}min"
  pids+=("$pid")
done < <(table)

echo "reap-orphan-sdk-claude: ${#pids[@]} orphan(s) $([ "$APPLY" = 1 ] && echo reaped || echo found, dry run: nothing killed)"
[ "$APPLY" = 1 ] || exit 0
[ "${#pids[@]}" -gt 0 ] || exit 0 # bash 3.2 (macOS) + set -u: an empty array expansion is an error
for p in ${pids[@]+"${pids[@]}"}; do $KILL -TERM "$p" 2>/dev/null || true; done
[ -n "${REAP_PS_FILE:-}" ] || sleep 5
for p in ${pids[@]+"${pids[@]}"}; do
  if [ -n "${REAP_PS_FILE:-}" ] || kill -0 "$p" 2>/dev/null; then $KILL -KILL "$p" 2>/dev/null || true; fi
done
exit 0
