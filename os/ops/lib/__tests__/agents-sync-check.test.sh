#!/usr/bin/env bash
# agents-sync-check.test.sh - behavioural test for agents-sync-check.sh. Sandboxed: temp HOME,
# temp foundation tree, the REAL sync-agents-md.sh as renderer. Cleans up after itself.
# Each case fails if the check is removed: drift must exit 1 and NAME the target; dry run must not write.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# installed beside the scripts (~/.claude/scripts) or in the foundation's os/ops/lib/__tests__
[ -f "$HERE/agents-sync-check.sh" ] || HERE="$(cd "$HERE/../.." && pwd)"
CHECK="$HERE/agents-sync-check.sh"
SYNC="${AGC_SYNC:-$HERE/sync-agents-md.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; F="$T/fdn"
mkdir -p "$H/.claude" "$H/.codex" "$H/.hermes" "$F/os/ops" "$F/os/cloud/hands/lib"
printf '# rules\n1. [M05] Open-PR cap 15 per repo.\n- TEAM-WAY-1221 builders\n' > "$H/.claude/CLAUDE.md"
printf 'You are Ember. Read ~/.claude/CLAUDE.md first. TEAM-WAY-1221.\n' > "$H/.hermes/SOUL.md"
printf '#!/bin/sh\n( cd "$CWD" && claude -p "$FULL_PROMPT" )\n' > "$F/os/ops/agent-dispatch.sh"
printf 'export const x = 1;\n' > "$F/os/cloud/hands/lib/job.mjs"
printf -- '- **PR-CAP-OFF-1221** (2026-12-21): cap off\n' > "$T/DEC.md"
export AGC_HOME="$H" AGC_SYNC="$SYNC" AGC_FDN="$F" AGC_DECISIONS="$T/DEC.md"

pass=0; failn=0
ok()  { pass=$((pass+1)); echo "ok   - $1"; }
bad() { failn=$((failn+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
run() { out=$(bash "$CHECK" "$@" 2>&1); rc=$?; }

# 1. no renders yet -> drift, names both targets, dry run writes nothing
run
[ "$rc" -eq 1 ] && ok "missing renders exit 1" || bad "missing renders exit 1 (rc=$rc)" "$out"
printf '%s' "$out" | grep -q 'DRIFT .*~/AGENTS.md' && printf '%s' "$out" | grep -q 'DRIFT .*~/.codex/AGENTS.md' \
  && ok "names both missing targets" || bad "names both missing targets" "$out"
[ ! -e "$H/AGENTS.md" ] && ok "dry run wrote nothing" || bad "dry run wrote nothing"

# 2. --apply renders, then clean -> exit 0
run --apply
[ "$rc" -eq 0 ] && ok "--apply then clean exits 0" || bad "--apply then clean exits 0 (rc=$rc)" "$out"
run
[ "$rc" -eq 0 ] && ok "clean dry run exits 0" || bad "clean dry run exits 0 (rc=$rc)" "$out"
printf '%s' "$out" | grep -q 'WARN .*Open-PR cap 15' && ok "flags cap-15 vs PR-CAP-OFF contradiction" || bad "contradiction WARN" "$out"
printf '%s' "$out" | grep -q 'UNMANAGED .*cloud hands' && ok "reports cloud hands UNMANAGED" || bad "hands UNMANAGED" "$out"

# 3. --strict turns UNMANAGED/WARN into failure
run --strict
[ "$rc" -eq 1 ] && ok "--strict fails on UNMANAGED/WARN" || bad "--strict (rc=$rc)" "$out"

# 4. one render drifts -> exit 1, names only that target, file left untouched
echo "hand edit" >> "$H/.codex/AGENTS.md"; before=$(cksum < "$H/.codex/AGENTS.md")
run
[ "$rc" -eq 1 ] && ok "edited render exits 1" || bad "edited render exits 1 (rc=$rc)" "$out"
printf '%s' "$out" | grep -q 'DRIFT .*~/.codex/AGENTS.md' && ok "names the drifted target" || bad "names drifted target" "$out"
printf '%s' "$out" | grep -q 'OK .*~/AGENTS.md ' && ok "other target still OK" || bad "other target OK" "$out"
[ "$(cksum < "$H/.codex/AGENTS.md")" = "$before" ] && ok "dry run left drifted file as is" || bad "dry run modified file"
run --apply >/dev/null

# 5. Ember pointer removed -> exit 1
printf 'You are Ember.\n' > "$H/.hermes/SOUL.md"
run
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'pointer to ~/.claude/CLAUDE.md is GONE' \
  && ok "missing SOUL pointer fails" || bad "missing SOUL pointer fails (rc=$rc)" "$out"
printf 'You are Ember. Read ~/.claude/CLAUDE.md first.\n' > "$H/.hermes/SOUL.md"

# 5b. generated rules block: stale -> DRIFT exit 1 (dry run keeps it), --apply re-renders -> OK
printf '%s\n' 'You are Ember. Read ~/.claude/CLAUDE.md first.' '<!-- ONE-WAY:BEGIN old -->' 'stale rules' '<!-- ONE-WAY:END -->' > "$H/.hermes/SOUL.md"
run
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'DRIFT .*rules block is stale' && ok "stale SOUL block fails" || bad "stale SOUL block (rc=$rc)" "$out"
grep -q 'stale rules' "$H/.hermes/SOUL.md" && ok "dry run kept SOUL as is" || bad "dry run modified SOUL"
run --apply
[ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q 'OK .*re-rendered' && ok "--apply re-renders SOUL block" || bad "SOUL --apply (rc=$rc)" "$out"
grep -q '^You are Ember' "$H/.hermes/SOUL.md" && ! grep -q 'stale rules' "$H/.hermes/SOUL.md" && ok "persona kept, old block replaced" || bad "persona/block"
run
printf '%s' "$out" | grep -q 'OK .*rules block matches' && ok "fresh SOUL block reports OK" || bad "fresh block OK" "$out"

# 6. dispatch drops user settings -> exit 1
printf '#!/bin/sh\nclaude -p --setting-sources project "$P"\n' > "$F/os/ops/agent-dispatch.sh"
run
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'DRIFT .*agent-dispatch' && ok "dispatch without user settings fails" || bad "dispatch drift (rc=$rc)" "$out"
printf '#!/bin/sh\nclaude -p "$P"\n' > "$F/os/ops/agent-dispatch.sh"

# 7. byte cap: source over cap -> exit 1
AGC_CAP=40 run --apply
[ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q 'FAIL .*CLAUDE.md' && ok "over-cap source fails" || bad "over-cap (rc=$rc)" "$out"

echo "# $pass passed, $failn failed"
[ "$failn" -eq 0 ]
