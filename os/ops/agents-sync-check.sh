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
# Plus (ONE-TRUTH-1222), so that nothing drifts away from the source:
#   - the source still equals its recorded hash + decision id (lib/rules-source.py). This DETECTS what the opt-in edit hook
#     (hooks/protect-global-rules.sh) cannot see: Bash writes and other programs.
#   - no lower file sets a different value for the same rule (rules-contradiction-check.py). The result is reused for
#     30 minutes, because the Stop check runs this at the end of every turn. The row then says "saved result from HH:MM". A change
#     in the source, the scanner or any file it reported on rescans at once; a NEW conflict elsewhere can wait for the 30 minutes.
#
# Usage: agents-sync-check.sh                  dry run (default): report only; writes nothing but the scan cache
#        agents-sync-check.sh --apply          re-render the AGENTS.md copies via sync-agents-md.sh, then re-check
#        agents-sync-check.sh --record <ID>    after a change on the owner's word: record the new hash under that decision id
#                                              (the id must be defined in DECISIONS.md and sit on a changed line); --apply never records
#        agents-sync-check.sh --fresh          do not reuse the last contradiction scan
#        agents-sync-check.sh --strict         UNMANAGED and WARN also fail
# Exit: 0 clean, 1 drift (render mismatch, missing pointer, cap exceeded, unrecorded change, contradiction), 2 usage/source error,
#       3 a part could not be checked or written (it wins over 1; the DRIFT rows are still printed). Not 2: a Stop hook that exits 2
#       blocks the session. A helper's exit code counts only together with the line that proves its answer.
# Env (tests): AGC_HOME AGC_SYNC AGC_FDN AGC_DECISIONS AGC_CAP
# OS_DECISIONS_FILE comes from the per-machine ~/.ebda-os.local.env (never in git)
# shellcheck disable=SC2088  # "~/..." below are labels for the reader, never paths
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
H="${AGC_HOME:-$HOME}"
SYNC="${AGC_SYNC:-$HOME/.claude/scripts/sync-agents-md.sh}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RRB="${AGC_RRB:-$HERE/render-rules-block.sh}"
FDN="${AGC_FDN:-${OS_HOME:-}}"
# private decisions log: path from the environment only (this script is public in ebda-foundation)
DEC="${AGC_DECISIONS:-${OS_DECISIONS_FILE:-}}"
CAP="${AGC_CAP:-16384}"
SRC="$H/.claude/CLAUDE.md"
SOUL="$H/.hermes/SOUL.md"

APPLY=0; STRICT=0; FRESH=0; RECORD=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --strict) STRICT=1 ;;
    --fresh) FRESH=1 ;;
    --record) shift; RECORD="${1:-}"; [ -n "$RECORD" ] || { echo "agents-sync-check: --record needs a decision id" >&2; exit 2; } ;;
    --dry-run) ;;
    -h|--help) sed -n 2,31p "$0"; exit 0 ;;   # the header above, up to the env line
    *) echo "agents-sync-check: unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[ -f "$SRC" ] || { echo "agents-sync-check: source $SRC missing" >&2; exit 2; }
[ -f "$SYNC" ] || { echo "agents-sync-check: renderer $SYNC missing" >&2; exit 2; }

fail=0; soft=0; broken=0
row() { printf '%-10s %-34s %s\n' "$1" "$2" "$3"; }
nocheck() { row FAIL "$1" "$2"; broken=1; }   # the check itself failed: no answer, so neither a match nor drift
bytes() { wc -c < "$1" | tr -d ' '; }

echo "agents-sync-check ($([ $APPLY -eq 1 ] && echo apply || echo dry-run)) source=$SRC"

# --- 1. source byte cap (always-loaded-cap.sh measures CLAUDE.md, not the AGENTS.md renders)
b=$(bytes "$SRC")
if [ "$b" -gt "$CAP" ]; then row FAIL "~/.claude/CLAUDE.md" "$b bytes > cap $CAP"; fail=1
else row OK "~/.claude/CLAUDE.md" "source, $b / $CAP bytes"; fi

# --- 1b. the source changed only on a recorded decision (hash + id)
RS="$HERE/lib/rules-source.py"
if [ -n "$RECORD" ]; then
  out=$(HOME="$H" OS_DECISIONS_FILE="$DEC" python3 -I "$RS" record "$RECORD" 2>&1); rc=$?
  case "$rc:$out" in
    "0:rules-source: recorded "*) row OK "~/.claude/CLAUDE.md" "$out" ;;
    *"nothing recorded"*) row FAIL "~/.claude/CLAUDE.md" "$out"; fail=1 ;;
    *) nocheck "~/.claude/CLAUDE.md" "recording failed (exit $rc): $(tail -1 <<<"$out")" ;;
  esac
fi
out=$(HOME="$H" python3 -I "$RS" check 2>&1); rc=$?
case "$rc:$out" in
  "0:unchanged since "*) row OK "~/.claude/CLAUDE.md" "$out" ;;
  "1:CHANGED since "*) row DRIFT "~/.claude/CLAUDE.md" "$out"; fail=1 ;;
  "3:no record yet"*) row UNMANAGED "~/.claude/CLAUDE.md" "$out"; soft=1 ;;
  *) nocheck "~/.claude/CLAUDE.md" "not compared with its record (exit $rc): $(tail -1 <<<"$out")" ;;
esac

# --- 2. byte-exact renders (sync-agents-md.sh owns the render; HOME scoped so tests stay sandboxed)
if [ "$APPLY" -eq 1 ]; then
  out=$(HOME="$H" bash "$SYNC" 2>&1); rc=$?; sed 's/^/           /' <<<"$out"
  [ "$rc" -eq 0 ] || nocheck "sync-agents-md.sh" "--apply failed (exit $rc): $(tail -1 <<<"$out")"
fi
drift_out=$(HOME="$H" bash "$SYNC" --check 2>&1); drc=$?
# exit 1 is an answer only when it names a copy; without that line the renderer died before it compared anything
named=0; for t in "$H/AGENTS.md" "$H/.codex/AGENTS.md"; do if grep -qxF "drift: $t" <<<"$drift_out"; then named=1; fi; done
[ "$drc" -ne 1 ] || [ "$named" -eq 1 ] || drc="1 without naming a copy"
for t in "$H/AGENTS.md" "$H/.codex/AGENTS.md"; do
  label="~${t#"$H"}"
  if [ "$drc" != 0 ] && [ "$drc" != 1 ]; then
    nocheck "$label" "not compared: the renderer failed (see below)"
  elif ! grep -qxF "drift: $t" <<<"$drift_out" && { [ ! -f "$t" ] || [ ! -s "$t" ]; }; then
    nocheck "$label" "missing or empty, but the renderer did not report it"
  elif grep -qxF "drift: $t" <<<"$drift_out"; then
    if [ -f "$t" ]; then row DRIFT "$label" "differs from render of CLAUDE.md (fix: --apply)"
    else row DRIFT "$label" "missing (fix: --apply)"; fi
    fail=1
  else
    # the cap is on the rules (step 1). A matching render is those bytes plus a fixed header line, so capping it again only
    # raised a false alarm when the source was within ~350 bytes of its cap (2026-12-22).
    row OK "$label" "render matches ($(bytes "$t") bytes with its header)"
  fi
done
[ "$drc" = 0 ] || [ "$drc" = 1 ] || nocheck "sync-agents-md.sh" "--check exited $drc: $drift_out"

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
    out=$(RRB_SRC="$SRC" bash "$RRB" --check "$SOUL" 2>&1); rc=$?
    case "$rc:$out" in
      0:*" up to date") row OK "~/.hermes/SOUL.md" "generated rules block matches the render" ;;
      1:*" block differs from render"|1:*" has no ONE-WAY block")
        if [ "$APPLY" -eq 0 ]; then row DRIFT "~/.hermes/SOUL.md" "generated rules block is stale (fix: --apply)"; fail=1
        elif out=$(RRB_SRC="$SRC" bash "$RRB" --write "$SOUL" 2>&1); then row OK "~/.hermes/SOUL.md" "generated rules block re-rendered (backup beside it)"
        else nocheck "~/.hermes/SOUL.md" "$(tail -1 <<<"$out")"; fi ;;
      *) nocheck "~/.hermes/SOUL.md" "rules block not compared (exit $rc): $(tail -1 <<<"$out")" ;;
    esac
  else
    row UNMANAGED "~/.hermes/SOUL.md" "hand-written restatements, no generated block (approval item)"; soft=1
  fi
fi

# --- 4. OS on the Mac: claude -p must load the user CLAUDE.md
AD="$FDN/os/ops/agent-dispatch.sh"
if [ ! -f "$AD" ]; then
  row UNMANAGED "os agent-dispatch.sh" "not found at $AD"; soft=1
else
  # read first, judge after: grep's 1 is "no such line", anything above it means the file was not read
  calls="$(grep -E 'claude -p|CLAUDE_BIN.*-p' "$AD" 2>/dev/null)"; grc=$?
  if [ "$grc" -gt 1 ]; then
    nocheck "os agent-dispatch.sh" "cannot read $AD (grep exit $grc)"
  elif grep -qE -- '--setting-sources +(project|local)([^,]|$)' <<<"$calls"; then
    row DRIFT "os agent-dispatch.sh" "claude -p excludes user settings: CLAUDE.md not loaded"; fail=1
  else
    row OK "os agent-dispatch.sh" "claude -p as Ahmad inherits ~/.claude/CLAUDE.md"
  fi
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

# --- 6. contradictions: a lower file that sets another value for a rule of the source
SCAN="$HERE/rules-contradiction-check.py"; CACHE="$H/.claude/rules-source/scan.txt"
key="$(cat "$SRC" "$SCAN" 2>/dev/null | cksum | tr ' ' '-')"
# checksum of every file the result reports on: once one of them is edited or removed, the saved result is no longer true
reported_sum() {
  sed -nE 's/^(CONFLICT|ALLOWED) +\[[a-z-]+\] ([^:]+):[0-9]+: .*/\2/p' <<<"$1" | sort -u | while IFS= read -r p; do
    case "$p" in "~/"*) p="$H/${p#\~/}" ;; esac
    echo "== $p"; cat "$p" 2>/dev/null || echo "(gone)"
  done | cksum | tr ' ' '-'
}
# saved result: line 1 source + scanner, 2 exit code, 3 reported files, 4 time of the scan, then the output
saved=""; scan_out=""; scan_rc=2
if [ "$FRESH" -eq 0 ] && [ -n "$(find "$CACHE" -mmin -30 2>/dev/null)" ] && [ "$(sed -n 1p "$CACHE")" = "$key" ]; then
  scan_rc=$(sed -n 2p "$CACHE"); scan_out=$(sed 1,4d "$CACHE")
  [ "$(sed -n 3p "$CACHE")" != "$(reported_sum "$scan_out")" ] || saved=" (saved result from $(sed -n 4p "$CACHE"), use --fresh)"
fi
if [ -z "$saved" ]; then
  scan_out=$(RCC_HOME="$H" OS_PROJECTS_DIR="${OS_PROJECTS_DIR:-}" OS_ORG="${OS_ORG:-}" OS_HOME="$FDN" nice python3 -I "$SCAN" 2>&1); scan_rc=$?
  # the scanner ends with its summary line; without it (a crash, python missing) there is no result to believe or to save
  if ! grep -qE '^rules-contradiction-check: [0-9]+ files, ' <<<"$(tail -1 <<<"$scan_out")"; then scan_rc="$scan_rc, no summary line"
  elif mkdir -p "${CACHE%/*}" 2>/dev/null && printf '%s\n%s\n%s\n%s\n%s\n' "$key" "$scan_rc" "$(reported_sum "$scan_out")" "$(date +%H:%M)" "$scan_out" > "$CACHE.$$" 2>/dev/null; then mv -f "$CACHE.$$" "$CACHE"; fi
fi
case "$scan_rc" in
  0) row OK "contradictions" "$(tail -1 <<<"$scan_out")$saved" ;;
  1) row DRIFT "contradictions" "$(tail -1 <<<"$scan_out")$saved"; fail=1 ;;
  *) nocheck "contradictions" "the check could not run fully (exit $scan_rc)$saved" ;;
esac
[ "$scan_rc" = 0 ] || sed 's/^/           /' <<<"$scan_out"

if [ "$broken" -ne 0 ]; then echo "result: FAILED (a part could not be checked$([ "$fail" -ne 0 ] && echo ', and there is drift'))"; exit 3; fi
if [ "$fail" -ne 0 ]; then echo "result: DRIFT"; exit 1; fi
if [ "$STRICT" -eq 1 ] && [ "$soft" -ne 0 ]; then echo "result: UNMANAGED/WARN (strict)"; exit 1; fi
echo "result: OK$([ "$soft" -ne 0 ] && echo ' (with UNMANAGED/WARN items: see plan)')"
exit 0
