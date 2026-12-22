#!/usr/bin/env bash
# agents-sync-check.test.sh - behavioural test for agents-sync-check.sh. Sandboxed: temp HOME,
# temp foundation tree, the REAL sync-agents-md.sh as renderer. Cleans up after itself.
# Each case fails if the check is removed: drift must exit 1 and NAME the target; dry run must not write.
# shellcheck disable=SC2088  # "~/..." below are the labels the check prints, never paths
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# installed beside the scripts (~/.claude/scripts) or in the foundation's os/ops/lib/__tests__
[ -f "$HERE/agents-sync-check.sh" ] || HERE="$(cd "$HERE/../.." && pwd)"
CHECK="$HERE/agents-sync-check.sh"
SYNC="${AGC_SYNC:-$HERE/sync-agents-md.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; F="$T/fdn"
mkdir -p "$H/.claude" "$H/.codex" "$H/.hermes" "$H/projects/app" "$F/os/ops" "$F/os/cloud/hands/lib"
cat > "$H/.claude/CLAUDE.md" <<'EOF'
# rules
## 1. Who
## 2. How
- Studio CI runs on GitHub-hosted runners; merge ONLY via `ops/merge-gate.sh`; stamp carrying is OFF.
- TEAM-WAY-1221 builders, every repo
## 3. Constitution
1. verify
## 4. Pointers
<!-- POLICY:BEGIN -->
ask.other=default
team.builders=nocap
team.verifiers=nocap
pr.softcap=nocap   # NO-CAPS-1222
<!-- POLICY:END -->
EOF
printf 'You are Ember. Read ~/.claude/CLAUDE.md first. TEAM-WAY-1221.\n' > "$H/.hermes/SOUL.md"
printf '#!/bin/sh\n( cd "$CWD" && claude -p "$FULL_PROMPT" )\n' > "$F/os/ops/agent-dispatch.sh"
printf 'export const x = 1;\n' > "$F/os/cloud/hands/lib/job.mjs"
printf -- '- **TEAM-WAY-1221** (2026-12-21): team\n- **NEW-WORD-1222** (2026-12-22): new\n' > "$T/DEC.md"
export AGC_HOME="$H" AGC_SYNC="$SYNC" AGC_FDN="$F" AGC_DECISIONS="$T/DEC.md" OS_PROJECTS_DIR="$H/projects" EBDA_OS_LOCAL_ENV="$T/none.env" RULES_SOURCE_MIN=100 RRB_MIN=100

pass=0; failn=0
ok()  { pass=$((pass+1)); echo "ok   - $1"; }
bad() { failn=$((failn+1)); echo "FAIL - $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /'; }
run() { out=$(bash "$CHECK" "$@" 2>&1); rc=$?; }
has() { grep -q "$1" <<<"$out"; }

# 1. no renders yet -> drift, names both targets, dry run writes nothing
run
[ "$rc" -eq 1 ] && ok "missing renders exit 1" || bad "missing renders exit 1 (rc=$rc)" "$out"
has 'DRIFT .*~/AGENTS.md' && has 'DRIFT .*~/.codex/AGENTS.md' && ok "names both missing targets" || bad "names both missing targets" "$out"
[ ! -e "$H/AGENTS.md" ] && ok "dry run wrote no copy" || bad "dry run wrote a copy"

# 2. --apply renders, then clean -> exit 0
run --apply
[ "$rc" -eq 0 ] && ok "--apply then clean exits 0" || bad "--apply then clean exits 0 (rc=$rc)" "$out"
run
[ "$rc" -eq 0 ] && ok "clean dry run exits 0" || bad "clean dry run exits 0 (rc=$rc)" "$out"
has 'UNMANAGED .*cloud hands' && ok "reports cloud hands UNMANAGED" || bad "hands UNMANAGED" "$out"
has 'UNMANAGED .*no record yet' && ok "says that the source has no record yet" || bad "no-record row" "$out"

# 3. --strict turns UNMANAGED/WARN into failure
run --strict
[ "$rc" -eq 1 ] && ok "--strict fails on UNMANAGED/WARN" || bad "--strict (rc=$rc)" "$out"

# 4. one render drifts -> exit 1, names only that target, file left untouched
echo "hand edit" >> "$H/.codex/AGENTS.md"; before=$(cksum < "$H/.codex/AGENTS.md")
run
[ "$rc" -eq 1 ] && ok "edited render exits 1" || bad "edited render exits 1 (rc=$rc)" "$out"
has 'DRIFT .*~/.codex/AGENTS.md' && ok "names the drifted target" || bad "names drifted target" "$out"
has 'OK .*~/AGENTS.md ' && ok "other target still OK" || bad "other target OK" "$out"
[ "$(cksum < "$H/.codex/AGENTS.md")" = "$before" ] && ok "dry run left drifted file as is" || bad "dry run modified file"
run --apply

# 5. Ember pointer removed -> exit 1
printf 'You are Ember.\n' > "$H/.hermes/SOUL.md"
run
[ "$rc" -eq 1 ] && has 'pointer to ~/.claude/CLAUDE.md is GONE' && ok "missing SOUL pointer fails" || bad "missing SOUL pointer fails (rc=$rc)" "$out"
printf 'You are Ember. Read ~/.claude/CLAUDE.md first.\n' > "$H/.hermes/SOUL.md"

# 5b. generated rules block: stale -> DRIFT exit 1 (dry run keeps it), --apply re-renders -> OK
printf '%s\n' 'You are Ember. Read ~/.claude/CLAUDE.md first.' '<!-- ONE-WAY:BEGIN old -->' 'stale rules' '<!-- ONE-WAY:END -->' > "$H/.hermes/SOUL.md"
run
[ "$rc" -eq 1 ] && has 'DRIFT .*rules block is stale' && ok "stale SOUL block fails" || bad "stale SOUL block (rc=$rc)" "$out"
grep -q 'stale rules' "$H/.hermes/SOUL.md" && ok "dry run kept SOUL as is" || bad "dry run modified SOUL"
run --apply
[ "$rc" -eq 0 ] && has 'OK .*re-rendered' && ok "--apply re-renders SOUL block" || bad "SOUL --apply (rc=$rc)" "$out"
grep -q '^You are Ember' "$H/.hermes/SOUL.md" && ! grep -q 'stale rules' "$H/.hermes/SOUL.md" && ok "persona kept, old block replaced" || bad "persona/block"
run
has 'OK .*rules block matches' && ok "fresh SOUL block reports OK" || bad "fresh block OK" "$out"

# 5c. an empty source: --apply changes no agent's file, and nothing is called a match
cp "$H/.claude/CLAUDE.md" "$T/whole"; before=$(cat "$H/AGENTS.md" "$H/.codex/AGENTS.md" "$H/.hermes/SOUL.md" | cksum); : > "$H/.claude/CLAUDE.md"
run --apply
{ [ "$rc" -eq 3 ] && [ "$(cat "$H/AGENTS.md" "$H/.codex/AGENTS.md" "$H/.hermes/SOUL.md" | cksum)" = "$before" ]; } && ok "--apply with an empty source leaves every copy alone" || bad "empty source (rc=$rc)" "$out"
{ ! has 'render matches' && ! has 'matches the render' && has 'FAIL .*~/AGENTS.md' && has 'FAIL .*SOUL.md'; } && ok "a renderer that refuses is a FAIL, never a match" || bad "refusal shown as OK" "$out"
cp "$T/whole" "$H/.claude/CLAUDE.md"

# 5d. "the tool failed" (exit 3, FAIL) is never "no difference", and never plain drift (exit 1)
failed() {  # <case> <words a FAIL row must hold>
  { [ "$rc" -eq 3 ] && has "FAIL .*$2" && ! has 'result: OK' && ! has 'render matches'; } && ok "$1: FAIL, exit 3" || bad "$1 (rc=$rc)" "$out"; }
mkdir -p "$T/nomktemp"; printf '#!/bin/sh\necho "mktemp: No space left on device" >&2\nexit 1\n' > "$T/nomktemp/mktemp"; chmod +x "$T/nomktemp/mktemp"
PATH="$T/nomktemp:$PATH" run; failed "no temp file (disk full)" '~/AGENTS.md'
has 'FAIL .*SOUL.md' && ok "no temp file: the SOUL block is a FAIL too" || bad "SOUL without a temp dir" "$out"
PATH="$T/nomktemp:$PATH" run --apply; failed "no temp file with --apply" '~/.codex/AGENTS.md'
printf 'exit 1\n' > "$T/silent.sh"
AGC_SYNC="$T/silent.sh" run; failed "a renderer that exits 1 without naming a copy" '~/AGENTS.md'
mv "$H/AGENTS.md" "$T/kept"; printf 'exit 0\n' > "$T/yes.sh"
AGC_SYNC="$T/yes.sh" run
{ [ "$rc" -eq 3 ] && has 'FAIL .*~/AGENTS.md'; } && ok "a missing copy is never a match, whatever the renderer says" || bad "missing copy passed (rc=$rc)" "$out"
: > "$H/AGENTS.md"; AGC_SYNC="$T/yes.sh" run
{ [ "$rc" -eq 3 ] && has 'FAIL .*~/AGENTS.md'; } && ok "an empty copy is never a match" || bad "empty copy passed (rc=$rc)" "$out"
rm "$H/AGENTS.md"; mkdir "$H/AGENTS.md"; run; failed "a copy that cannot be compared (a directory)" '~/AGENTS.md'
rmdir "$H/AGENTS.md"; mv "$T/kept" "$H/AGENTS.md"
printf 'exit 1\n' > "$T/rrb.sh"; cp "$H/.hermes/SOUL.md" "$T/soul"
AGC_RRB="$T/rrb.sh" run --apply
{ [ "$rc" -eq 3 ] && has 'FAIL .*SOUL.md' && cmp -s "$T/soul" "$H/.hermes/SOUL.md"; } && ok "a block renderer that dies with exit 1 is a FAIL, and nothing is re-rendered" || bad "dead block renderer (rc=$rc)" "$out"
# a scanner or record helper that dies (python also exits 1 then) is not "contradictions found" / "source changed"
mkdir -p "$T/crash/lib"; cp "$HERE/agents-sync-check.sh" "$HERE/sync-agents-md.sh" "$HERE/render-rules-block.sh" "$T/crash/"; cp "$HERE/lib/rules-source.py" "$HERE/lib/os-config.sh" "$T/crash/lib/"
echo 'raise RuntimeError("scanner died")' > "$T/crash/rules-contradiction-check.py"
out=$(bash "$T/crash/agents-sync-check.sh" --fresh 2>&1); rc=$?
{ [ "$rc" -eq 3 ] && has 'FAIL .*contradictions'; } && ok "a scanner that dies is a FAIL" || bad "dead scanner (rc=$rc)" "$out"
[ ! -e "$H/.claude/rules-source/scan.txt" ] || ! grep -q 'scanner died' "$H/.claude/rules-source/scan.txt" && ok "a dead scan is not saved for the next run" || bad "dead scan cached"
echo 'pass' > "$T/crash/rules-contradiction-check.py"
out=$(bash "$T/crash/agents-sync-check.sh" --fresh 2>&1); rc=$?
{ [ "$rc" -eq 3 ] && has 'FAIL .*contradictions'; } && ok "a scanner that says nothing is a FAIL, not clean" || bad "silent scanner (rc=$rc)" "$out"
cp "$HERE/rules-contradiction-check.py" "$T/crash/"; echo 'raise SystemExit(1)' > "$T/crash/lib/rules-source.py"
out=$(bash "$T/crash/agents-sync-check.sh" --fresh 2>&1); rc=$?
{ [ "$rc" -eq 3 ] && has 'FAIL .*~/.claude/CLAUDE.md'; } && ok "a record helper that dies is a FAIL, not a changed source" || bad "dead record helper (rc=$rc)" "$out"

# 5e. a copy that is a link to the source: nothing is written, the source stays byte for byte (P1 of the review: `put` followed the link)
for kind in symlink hardlink; do
  mv "$H/AGENTS.md" "$T/kept"; if [ $kind = symlink ]; then ln -s "$H/.claude/CLAUDE.md" "$H/AGENTS.md"; else ln "$H/.claude/CLAUDE.md" "$H/AGENTS.md"; fi
  run --apply
  { [ "$rc" -eq 3 ] && has 'FAIL .*~/AGENTS.md' && has 'is the source itself' && cmp -s "$T/whole" "$H/.claude/CLAUDE.md"; } && ok "copy is a $kind to the source: FAIL, source untouched" || bad "$kind to the source (rc=$rc)" "$out"
  rm "$H/AGENTS.md"; cp "$T/whole" "$H/.claude/CLAUDE.md"; mv "$T/kept" "$H/AGENTS.md"
done
run --fresh; [ "$rc" -eq 0 ] && ok "clean again after the failures" || bad "not clean again (rc=$rc)" "$out"

# 6. dispatch drops user settings -> exit 1
printf '#!/bin/sh\nclaude -p --setting-sources project "$P"\n' > "$F/os/ops/agent-dispatch.sh"
run
[ "$rc" -eq 1 ] && has 'DRIFT .*agent-dispatch' && ok "dispatch without user settings fails" || bad "dispatch drift (rc=$rc)" "$out"
printf '#!/bin/sh\nclaude -p "$P"\n' > "$F/os/ops/agent-dispatch.sh"

# 7. byte cap: source over cap -> exit 1; a source just under it stays clean although the render's header line pushes the copy over
n=$(wc -c < "$H/.claude/CLAUDE.md" | tr -d ' ')
AGC_CAP=40 run
[ "$rc" -eq 1 ] && has 'FAIL .*CLAUDE.md' && ok "over-cap source fails" || bad "over-cap (rc=$rc)" "$out"
AGC_CAP="$n" run
[ "$rc" -eq 0 ] && ok "a source at its cap is not failed for the render's header" || bad "header counted against the cap (rc=$rc)" "$out"

# 8. contradictions (ONE-TRUTH-1222): a lower file with another value -> exit 1 with file:line; the scan is reused, --fresh rescans
printf '# app\nSoft cap: 25 open PRs per repo.\n' > "$H/projects/app/CLAUDE.md"
run
[ "$rc" -eq 0 ] && has 'saved result from [0-2][0-9]:[0-5][0-9], use --fresh' && ok "a recent scan is reused while the source is unchanged, and says so" || bad "scan not reused or silent about it (rc=$rc)" "$out"
run --fresh
[ "$rc" -eq 1 ] && has 'DRIFT .*contradictions' && has 'CONFLICT \[pr-cap\] ~/projects/app/CLAUDE.md:2' && ! has 'saved result' && ok "--fresh reports the conflicting line" || bad "contradiction (rc=$rc)" "$out"
run
[ "$rc" -eq 1 ] && has 'CONFLICT \[pr-cap\]' && has 'saved result from' && ok "a reused scan keeps its conflicts" || bad "cached conflict lost (rc=$rc)" "$out"
printf '# app\nno cap here\n' > "$H/projects/app/CLAUDE.md"; run
[ "$rc" -eq 0 ] && ! has 'saved result' && ok "fixing a reported file rescans at once, without --fresh" || bad "a fixed conflict is still shown (rc=$rc)" "$out"
printf '# app\nSoft cap: 25 open PRs per repo.\n' > "$H/projects/app/CLAUDE.md"; run --fresh
rm "$H/projects/app/CLAUDE.md"; run
[ "$rc" -eq 0 ] && ok "removing a reported file rescans too" || bad "still dirty (rc=$rc)" "$out"

# 9. the source's record: only a defined id on a changed line records; a silent write is drift, and --apply cannot launder it
run --record NOT-THERE-1222
[ "$rc" -eq 1 ] && has 'FAIL .*not defined' && ok "--record refuses an undefined id" || bad "undefined id (rc=$rc)" "$out"
run --record TEAM-WAY-1221
[ "$rc" -eq 0 ] && has 'OK .*unchanged since .*TEAM-WAY-1221' && ok "--record stores hash and id" || bad "record (rc=$rc)" "$out"
echo '- a rule nobody decided' >> "$H/.claude/CLAUDE.md"
run --apply
[ "$rc" -eq 1 ] && has 'DRIFT .*CHANGED since the record' && ok "an unrecorded change stays drift after --apply" || bad "laundered by --apply (rc=$rc)" "$out"
echo '- a decided rule (NEW-WORD-1222)' >> "$H/.claude/CLAUDE.md"
run --record NEW-WORD-1222 --apply
[ "$rc" -eq 0 ] && ok "--record with the new id, then clean" || bad "record new id (rc=$rc)" "$out"
run --record
[ "$rc" -eq 2 ] && ok "--record without an id is a usage error" || bad "--record without id (rc=$rc)" "$out"

echo "# $pass passed, $failn failed"
[ "$failn" -eq 0 ]
