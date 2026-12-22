#!/usr/bin/env bash
# hooks/protect-global-rules.sh + lib/rules-source.py (ONE-TRUTH-1222): generated copies are never edited by hand, the rule source
# changes only with a decision id that DECISIONS.md defines, everything else is untouched, and it fails closed for those files only.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; OPS="$(pwd)"
T="$(mktemp -d)"; T="$(cd "$T" && pwd -P)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home" EBDA_OS_LOCAL_ENV="$T/none.env" OS_DECISIONS_FILE="$T/DEC log's.md"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$HOME/.hermes" "$T/repo"
_pass=0; _fail=0
ok() { echo "PASS: $1"; _pass=$((_pass+1)); }
no() { echo "FAIL: $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; _fail=$((_fail+1)); }
SRC="$HOME/.claude/CLAUDE.md"; SOUL="$HOME/.hermes/SOUL.md"
export RULES_SOURCE_MIN=60
printf '# rules\n- no cap (OLD-RULE-1)\n- merge via the gate\n## 1. a\n## 2. b\n## 3. c\n## 4. d\n' > "$SRC"
printf 'You are Ember.\n<!-- ONE-WAY:BEGIN x -->\nshared rules\n<!-- ONE-WAY:END -->\nBe kind.\n' > "$SOUL"
echo render > "$HOME/AGENTS.md"; echo render > "$HOME/.codex/AGENTS.md"; echo repo > "$T/repo/AGENTS.md"; echo repo > "$T/repo/CLAUDE.md"
printf '%s\n' '- **NEW-RULE-1222** (2026-12-22): "do it"; see also MENTIONED-ONLY-9' '- 2026-12-14 PLAIN-STYLE-1 (x): y' '- **OLD-RULE-1** (z)' > "$OS_DECISIONS_FILE"

edit()  { jq -cn --arg p "$1" --arg o "$2" --arg n "$3" --arg t "${4:-Edit}" '{tool_name:$t,tool_input:{file_path:$p,old_string:$o,new_string:$n}}'; }
write() { jq -cn --arg p "$1" --arg c "$2" '{tool_name:"Write",tool_input:{file_path:$p,content:$c}}'; }
run()   { err=$(printf '%s' "$1" | bash "${HOOK:-$OPS/hooks/protect-global-rules.sh}" 2>&1 >/dev/null); rc=$?; }
deny()  { run "$2"; { [ "$rc" = 2 ] && grep -q "${3:-Denied}" <<<"$err"; } && ok "denies $1" || no "did not deny $1 (rc=$rc)" "$err"; }
allow() { run "$2"; [ "$rc" = 0 ] && ok "allows $1" || no "wrongly denied $1 (rc=$rc)" "$err"; }

# generated copies
deny  "an edit to the home AGENTS.md, naming the source" "$(edit "$HOME/AGENTS.md" render x)" 'GENERATED from ~/.claude/CLAUDE.md'
deny  "a write to the Codex copy, even with a valid id" "$(write "$HOME/.codex/AGENTS.md" 'NEW-RULE-1222')" 'agents-sync-check.sh --apply'
deny  "the copy through .. in the path" "$(edit "$HOME/.claude/../AGENTS.md" render x)"
# shellcheck disable=SC2088  # the literal tilde is the case under test
deny  "the copy through ~" "$(edit '~/AGENTS.md' render x)"
ln -s "$HOME/AGENTS.md" "$T/link.md"
deny  "the copy through a symlink" "$(edit "$T/link.md" render x)"
deny  "a relative path from the payload's cwd" "$(jq -cn --arg c "$HOME" '{cwd:$c,tool_name:"Edit",tool_input:{file_path:"AGENTS.md",old_string:"render",new_string:"x"}}')"
allow "a repo's own AGENTS.md" "$(edit "$T/repo/AGENTS.md" repo x)"
allow "a repo's own CLAUDE.md without an id" "$(edit "$T/repo/CLAUDE.md" repo x)"

# SOUL.md: persona yes, block no
allow "a persona edit in SOUL.md" "$(edit "$SOUL" 'Be kind.' 'Be brief.')"
deny  "an edit inside the ONE-WAY block" "$(edit "$SOUL" 'shared rules' 'my rules')" 'ONE-WAY block'
deny  "removing the block's marker" "$(edit "$SOUL" '<!-- ONE-WAY:END -->' '')"
deny  "a full rewrite that drops the block" "$(write "$SOUL" 'You are Ember.')"
allow "a full rewrite that keeps the block" "$(write "$SOUL" "$(printf 'New persona.\n<!-- ONE-WAY:BEGIN x -->\nshared rules\n<!-- ONE-WAY:END -->')")"

# the source
deny  "a source edit without an id" "$(edit "$SRC" 'merge via the gate' 'merge as you like')" 'ids on them now: none'
allow "a source edit citing a defined id" "$(edit "$SRC" 'merge via the gate' 'merge via the gate (NEW-RULE-1222)')"
allow "an id from an undecorated decision line" "$(edit "$SRC" 'merge via the gate' 'merge (PLAIN-STYLE-1)')"
deny  "an invented id" "$(edit "$SRC" 'merge via the gate' 'merge (MADE-UP-1222)')" 'MADE-UP-1222'
deny  "an id that the log only mentions" "$(edit "$SRC" 'merge via the gate' 'merge (MENTIONED-ONLY-9)')"
deny  "a full rewrite whose only valid id sits on an unchanged line" "$(write "$SRC" "$(printf '# rules\n- no cap (OLD-RULE-1)\n- merge as you like')")"
allow "MultiEdit when one changed line cites the id" "$(jq -cn --arg p "$SRC" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{old_string:"# rules",new_string:"# rules (NEW-RULE-1222)"},{old_string:"gate",new_string:"gates"}]}}')"
deny  "MultiEdit without an id" "$(jq -cn --arg p "$SRC" '{tool_name:"MultiEdit",tool_input:{file_path:$p,edits:[{old_string:"gate",new_string:"gates"}]}}')"

# fails closed for the rule files, stays out of the way elsewhere
good="$(edit "$SRC" 'merge via the gate' 'merge (NEW-RULE-1222)')"
OS_DECISIONS_FILE="$T/absent.md" deny "a source edit when the decisions log cannot be read" "$good" 'Failing closed'
OS_DECISIONS_FILE="" deny "a source edit when the log path is not set" "$good" 'Failing closed'
OS_DECISIONS_FILE="$T/absent.md" allow "other files when the log cannot be read" "$(edit "$T/repo/CLAUDE.md" repo x)"
deny  "an unreadable payload that names a rule file" '{"tool_name":"Edit", CLAUDE.md'
allow "an unreadable payload about something else" '{nope'
allow "a Bash call (stated gap: covered by detection)" "$(jq -cn --arg p "$HOME/AGENTS.md" '{tool_name:"Bash",tool_input:{command:("echo x > "+$p)}}')"
mkdir -p "$T/alone/hooks"; cp "$OPS/hooks/protect-global-rules.sh" "$T/alone/hooks/"
HOOK="$T/alone/hooks/protect-global-rules.sh" deny "rule files when its helper is missing" "$good" 'Failing closed'
HOOK="$T/alone/hooks/protect-global-rules.sh" allow "other files when its helper is missing" "$(edit "$T/repo/x.ts" a b)"

# the record: a Bash write is detected, and is not recorded without a valid id on a changed line
rs() { rout=$(python3 -I "$OPS/lib/rules-source.py" "$@" 2>&1); rrc=$?; }
rs check;                [ "$rrc" = 3 ] && ok "no record yet is its own answer (3)" || no "no record (rc=$rrc)" "$rout"
rs record MADE-UP-1222;  [ "$rrc" = 1 ] && ok "refuses to record under an undefined id" || no "recorded an undefined id" "$rout"
rs record OLD-RULE-1;    [ "$rrc" = 0 ] && ok "records the first state under a defined id in the file" || no "first record (rc=$rrc)" "$rout"
rs check;                [ "$rrc" = 0 ] && ok "unchanged source matches its record" || no "check after record (rc=$rrc)" "$rout"
echo '- sneaky rule' >> "$SRC"
rs check;                { [ "$rrc" = 1 ] && grep -q 'CHANGED since the record' <<<"$rout"; } && ok "a Bash write to the source is detected" || no "Bash write missed (rc=$rrc)" "$rout"
rs record OLD-RULE-1;    [ "$rrc" = 1 ] && ok "an id that is on no changed line cannot bless the change" || no "blessed by an old id" "$rout"
echo '- real rule (NEW-RULE-1222)' >> "$SRC"
rs record NEW-RULE-1222; [ "$rrc" = 0 ] && ok "records the change under the id its new line cites" || no "record (rc=$rrc)" "$rout"
OS_DECISIONS_FILE="$T/absent.md" rs record NEW-RULE-1222; [ "$rrc" = 2 ] && ok "recording fails closed without the log" || no "recorded without the log (rc=$rrc)" "$rout"

cp "$SRC" "$T/whole"; printf '# rules\n- half of it (NEW-RULE-1222), long enough for the size check of this fixture\n## 1. a\n' > "$SRC"
rs record NEW-RULE-1222; { [ "$rrc" = 1 ] && grep -q 'not complete' <<<"$rout"; } && ok "a cut-off source is not recorded as the approved one" || no "recorded a cut-off source (rc=$rrc)" "$rout"
cp "$T/whole" "$SRC"

# "cannot tell" (2) is never "changed" (1) and never "no record yet" (3)
R="$HOME/.claude/rules-source"; cp "$R/record" "$T/record"
rm "$R/record"; rs check; { [ "$rrc" = 2 ] && grep -q 'record is gone' <<<"$rout"; } && ok "a deleted record beside its saved copy is reported, not 'no record yet'" || no "deleted record (rc=$rrc)" "$rout"
echo 'half' > "$R/record"; rs check; { [ "$rrc" = 2 ] && grep -q 'damaged' <<<"$rout"; } && ok "a damaged record is a failure (2), not a changed source" || no "damaged record (rc=$rrc)" "$rout"
cp "$T/record" "$R/record"
RULES_SOURCE_MIN=abc rs complete "$SRC"; [ "$rrc" = 2 ] && ok "an unexpected error exits 2, not python's 1" || no "crash (rc=$rrc)" "$rout"

# put never writes to the source, whatever link the target is
printf 'replacement\n' > "$T/new"; before="$(cksum < "$SRC")"
for kind in symlink hardlink; do
  rm -f "$T/link"; if [ $kind = symlink ]; then ln -s "$SRC" "$T/link"; else ln "$SRC" "$T/link"; fi
  rs put "$T/new" "$T/link"
  { [ "$rrc" = 2 ] && grep -q 'is the source itself' <<<"$rout" && [ "$(cksum < "$SRC")" = "$before" ] && [ "$(cksum < "$T/link")" = "$before" ]; } && ok "put refuses a $kind to the source" || no "put through a $kind (rc=$rrc)" "$rout"
done
rs put "$T/new" "$SRC"; { [ "$rrc" = 2 ] && [ "$(cksum < "$SRC")" = "$before" ]; } && ok "put refuses the source by its own name" || no "put on the source (rc=$rrc)" "$rout"

echo "protect-global-rules: $_pass passed, $_fail failed"
[ "$_fail" = 0 ]
