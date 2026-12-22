#!/usr/bin/env bash
# --------------------------------------------------------------------
# claude-hook declaration - read by ops/dead-gate-detect.sh, which reports a declared hook that is not registered in
# ~/.claude/settings.json. This hook is OPT-IN: only the owner registers it (install-hooks.sh --with protect-global-rules).
# claude-hook: PreToolUse
# --------------------------------------------------------------------
# protect-global-rules.sh - nothing changes underneath the ONE rule source (ONE-TRUTH-1222).
#
# DENIES Edit / Write / MultiEdit to:
#   ~/AGENTS.md, ~/.codex/AGENTS.md           generated copies: always
#   ~/.hermes/SOUL.md                         when the ONE-WAY block would change (the persona text stays editable)
#   ~/.claude/CLAUDE.md                       unless the changed lines carry a decision id that DECISIONS.md defines
# FAILS CLOSED for those files only: decisions log unreadable, target unreadable, helper missing.
#
# WHAT IT DOES NOT COVER, on purpose stated here:
#   - Bash writes (cat >, sed -i, cp, python, an editor), other programs and other agents (Codex, Hermes). A PreToolUse hook on
#     the edit tools never sees them, and guessing from a command string gives both misses and false alarms.
#   - Truth of the citation: an existing but unrelated id passes.
#   Both gaps are covered by DETECTION, not prevention: agents-sync-check.sh compares the file with the recorded hash + id
#   (`--record <ID>`) and the copies with a fresh render; the Stop check and the weekly drift-watch job run it. An edit that was
#   made and undone between two checks is not seen.
#
# stdin: Claude Code PreToolUse payload. exit 0 = allow, exit 2 = deny.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# OS_DECISIONS_FILE comes from the per-machine env file through the one loader; a value already in the environment wins only if the file sets none
# shellcheck source=../lib/os-config.sh
. "$HERE/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
payload="$(cat 2>/dev/null || true)"
if [ ! -f "$HERE/lib/rules-source.py" ] || ! command -v python3 >/dev/null 2>&1; then
  if grep -qE '"tool_name" *: *"(Edit|Write|MultiEdit)"' <<<"$payload" && grep -qiE '(CLAUDE|AGENTS|SOUL)\.md' <<<"$payload"; then
    echo "[protect-global-rules] Denied: helper lib/rules-source.py or python3 is missing, so a rule-file edit cannot be judged. Failing closed." >&2
    exit 2
  fi
  exit 0
fi
export OS_DECISIONS_FILE="${OS_DECISIONS_FILE:-}"
printf '%s' "$payload" | python3 -I "$HERE/lib/rules-source.py" hook
