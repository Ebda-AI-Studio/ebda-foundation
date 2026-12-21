#!/usr/bin/env bash
# agents-sync-check.sh - "one way for all agents" drift report (ONE-WAY-ALL-AGENTS-1222).
#
# ONE canonical rule source: ~/.claude/CLAUDE.md ("Where rules go", Ahmad 12-22).
# Every agent must get those rules, either as a byte-exact render or through a pointer:
#   Claude Code      ~/.claude/CLAUDE.md                       SOURCE (byte cap 16384)
#   Codex/others     ~/AGENTS.md, ~/.codex/AGENTS.md           RENDER  (sync-agents-md.sh; checked with its --check)
#   Hermes / Ember   ~/.hermes/SOUL.md                         POINTER (must name ~/.claude/CLAUDE.md); restated
#                                                              decision IDs reported; a generated block
#                                                              (<!-- ONE-WAY:BEGIN/END -->) is UNMANAGED until approved
#   OS on the Mac    ebda-foundation os/ops/agent-dispatch.sh  INHERITS (claude -p as Ahmad loads the user CLAUDE.md)
#                                                              unless it passes --setting-sources without "user"
#   OS cloud hands   os/cloud/hands (sandbox HOME)             UNMANAGED: user rules never reach the container
# Plus known contradictions between the source and later decisions (WARN).
#
# Usage: agents-sync-check.sh            dry run (default): report only, write nothing
#        agents-sync-check.sh --apply    re-render the AGENTS.md copies via sync-agents-md.sh, then re-check
#        agents-sync-check.sh --strict   UNMANAGED and WARN also fail
# Exit: 0 clean, 1 drift (render mismatch, missing pointer, cap exceeded), 2 usage/source error.
# Env (tests): AGC_HOME AGC_SYNC AGC_FDN AGC_DECISIONS AGC_CAP
# OS_DECISIONS_FILE comes from the per-machine ~/.ebda-os.local.env (never in git)
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
H="${AGC_HOME:-$HOME}"
SYNC="${AGC_SYNC:-$HOME/.claude/scripts/sync-agents-md.sh}"
RRB="${AGC_RRB:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/render-rules-block.sh}"
FDN="${AGC_FDN:-$H/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-foundation}"
# private decisions log: path from the environment only (this script is public in ebda-foundation)
DEC="${AGC_DECISIONS:-${OS_DECISIONS_FILE:-}}"
CAP="${AGC_CAP:-16384}"
SRC="$H/.claude/CLAUDE.md"
SOUL="$H/.hermes/SOUL.md"

APPLY=0; STRICT=0
for a in "$@"; do
  case "$a" in
    --apply) APPLY=1 ;;
    --strict) STRICT=1 ;;
    --dry-run) ;;
    -h|--help) sed -n 2,22p "$0"; exit 0 ;;
    *) echo "agents-sync-check: unknown argument $a" >&2; exit 2 ;;
  esac
done
[ -f "$SRC" ] || { echo "agents-sync-check: source $SRC missing" >&2; exit 2; }
[ -f "$SYNC" ] || { echo "agents-sync-check: renderer $SYNC missing" >&2; exit 2; }

fail=0; soft=0
row() { printf '%-10s %-34s %s\n' "$1" "$2" "$3"; }
bytes() { wc -c < "$1" | tr -d ' '; }

echo "agents-sync-check ($([ $APPLY -eq 1 ] && echo apply || echo dry-run)) source=$SRC"

# --- 1. source byte cap (always-loaded-cap.sh measures CLAUDE.md, not the AGENTS.md renders)
b=$(bytes "$SRC")
if [ "$b" -gt "$CAP" ]; then row FAIL "~/.claude/CLAUDE.md" "$b bytes > cap $CAP"; fail=1
else row OK "~/.claude/CLAUDE.md" "source, $b / $CAP bytes"; fi

# --- 2. byte-exact renders (sync-agents-md.sh owns the render; HOME scoped so tests stay sandboxed)
if [ "$APPLY" -eq 1 ]; then HOME="$H" bash "$SYNC" | sed 's/^/           /'; fi
drift_out=$(HOME="$H" bash "$SYNC" --check 2>&1); drc=$?
for t in "$H/AGENTS.md" "$H/.codex/AGENTS.md"; do
  label="~${t#"$H"}"
  if printf '%s\n' "$drift_out" | grep -qxF "drift: $t"; then
    if [ -f "$t" ]; then row DRIFT "$label" "differs from render of CLAUDE.md (fix: --apply)"
    else row DRIFT "$label" "missing (fix: --apply)"; fi
    fail=1
  else
    tb=$(bytes "$t")
    if [ "$tb" -gt "$CAP" ]; then row FAIL "$label" "render $tb bytes > cap $CAP"; fail=1
    else row OK "$label" "render matches ($tb bytes)"; fi
  fi
done
[ "$drc" -gt 1 ] && { row FAIL "sync-agents-md.sh" "--check exited $drc: $drift_out"; fail=1; }

# --- 3. Hermes / Ember: pointer + restated IDs
if [ ! -f "$SOUL" ]; then
  row UNMANAGED "~/.hermes/SOUL.md" "not found (no Hermes on this host?)"; soft=1
else
  if grep -qF "~/.claude/CLAUDE.md" "$SOUL" || grep -qF "$H/.claude/CLAUDE.md" "$SOUL"; then
    row OK "~/.hermes/SOUL.md" "points at ~/.claude/CLAUDE.md"
  else
    row DRIFT "~/.hermes/SOUL.md" "pointer to ~/.claude/CLAUDE.md is GONE: Ember no longer reads the rules"; fail=1
  fi
  ids_src=$(grep -oE '\b[A-Z][A-Z0-9]+(-[A-Z0-9]+)*-[0-9]{4}\b' "$SRC" | sort -u)
  ids_soul=$(grep -oE '\b[A-Z][A-Z0-9]+(-[A-Z0-9]+)*-[0-9]{4}\b' "$SOUL" | sort -u)
  only_src=$(comm -23 <(printf '%s\n' "$ids_src") <(printf '%s\n' "$ids_soul") | grep . | tr '\n' ' ')
  [ -n "$only_src" ] && row INFO "~/.hermes/SOUL.md" "reaches via pointer only (not restated): $only_src"
  if grep -q 'ONE-WAY:BEGIN' "$SOUL"; then
    if RRB_SRC="$SRC" bash "$RRB" --check "$SOUL" >/dev/null 2>&1; then
      row OK "~/.hermes/SOUL.md" "generated rules block matches the render"
    elif [ "$APPLY" -eq 1 ] && RRB_SRC="$SRC" bash "$RRB" --write "$SOUL" >/dev/null 2>&1; then
      row OK "~/.hermes/SOUL.md" "generated rules block re-rendered (backup beside it)"
    else
      row DRIFT "~/.hermes/SOUL.md" "generated rules block is stale (fix: --apply)"; fail=1
    fi
  else
    row UNMANAGED "~/.hermes/SOUL.md" "hand-written restatements, no generated block (approval item)"; soft=1
  fi
fi

# --- 4. OS on the Mac: claude -p must load the user CLAUDE.md
AD="$FDN/os/ops/agent-dispatch.sh"
if [ ! -f "$AD" ]; then
  row UNMANAGED "os agent-dispatch.sh" "not found at $AD"; soft=1
elif grep -E 'claude -p|CLAUDE_BIN.*-p' "$AD" | grep -qE -- '--setting-sources +(project|local)([^,]|$)'; then
  row DRIFT "os agent-dispatch.sh" "claude -p excludes user settings: CLAUDE.md not loaded"; fail=1
else
  row OK "os agent-dispatch.sh" "claude -p as Ahmad inherits ~/.claude/CLAUDE.md"
fi

# --- 5. OS cloud hands: sandbox HOME never carries the user rules
HJ="$FDN/os/cloud/hands/lib/job.mjs"
if [ -f "$HJ" ]; then
  if grep -qs 'HANDS_RULES_FILE' "$FDN/os/cloud/hands/lib/config.mjs"; then
    row INFO "os cloud hands" "reads HANDS_RULES_FILE (render-rules-block.sh --body); providing the file is deploy config"
  else
    row UNMANAGED "os cloud hands" "sandbox HOME, --setting-sources user -> no user rules; repo CLAUDE.md only"; soft=1
  fi
fi

# --- 6. known contradictions (source vs later decisions); add a line per ruling that supersedes source text
warn() { row WARN "$1" "$2"; soft=1; }
if grep -q 'Open-PR cap 15' "$SRC" && [ -f "$DEC" ] && grep -q 'PR-CAP-OFF-1221' "$DEC"; then
  warn "CLAUDE.md rule 7" "says 'Open-PR cap 15' but PR-CAP-OFF-1221 set OS_OPEN_PR_CAP=1000 (SOUL follows the decision)"
fi

if [ "$fail" -ne 0 ]; then echo "result: DRIFT"; exit 1; fi
if [ "$STRICT" -eq 1 ] && [ "$soft" -ne 0 ]; then echo "result: UNMANAGED/WARN (strict)"; exit 1; fi
echo "result: OK$([ "$soft" -ne 0 ] && echo ' (with UNMANAGED/WARN items: see plan)')"
exit 0
