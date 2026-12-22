#!/usr/bin/env bash
# drift-watch.sh reads the OS from $OS_HOME/os (os/ops + os/launchd/mac-local.list). Before 2026-11-10 it looked for $OS_HOME/ops,
# which does not exist in ebda-foundation, so every run exited 0 at "ops dir missing" (a silently dead watcher). Must fire: a
# Mac-local job that is not installed is reported. Must not fire: a template NOT in mac-local.list is not reported.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; OPS="$(pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
_pass=0; _fail=0
pass() { echo "PASS: $1"; _pass=$((_pass+1)); }
fail() { echo "FAIL: $1"; _fail=$((_fail+1)); }
F="$T/fdn"; mkdir -p "$F/os/ops/launchd" "$F/os/launchd" "$T/home/.claude/scripts" "$T/home/Library/LaunchAgents" "$T/home/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-store/.git" "$T/state"
printf '<plist><string>com.ebda.os.wanted</string></plist>\n' > "$F/os/ops/launchd/com.ebda.os.wanted.plist"
printf '<plist><string>com.ebda.os.brainjob</string></plist>\n' > "$F/os/ops/launchd/com.ebda.os.brainjob.plist"
printf 'wanted\tops/launchd/com.ebda.os.wanted.plist\n' > "$F/os/launchd/mac-local.list"
env HOME="$T/home" OS_STATE_DIR="$T/state" OS_PROJECTS_DIR="$T/home/Desktop/projects" OS_ORGS=Ebda-AI-Studio OS_HOME="$F" OS_LAUNCHD_PREFIX=com.ebda.os EBDA_OS_LOCAL_ENV="$T/none.env" bash "$OPS/drift-watch.sh" >"$T/out" 2>&1
grep -q 'ops dir missing' "$T/out" && fail "still looks for \$OS_HOME/ops" || pass "reads \$OS_HOME/os/ops"
grep -q 'PLIST-MISSING: com.ebda.os.wanted' "$T/out" && pass "a Mac-local job that is not installed is reported (must fire)" || { fail "missing wanted not reported"; cat "$T/out"; }
grep -q 'com.ebda.os.brainjob' "$T/out" && fail "a brain-run template was reported missing" || pass "templates outside mac-local.list are not expected (must not fire)"
# INSTALL-1: an opt-in job (3rd column optin=VAR) is expected only when VAR=1, and the flag column is not read as part of the path
printf '<plist><string>com.ebda.os.optjob</string></plist>\n' > "$F/os/ops/launchd/com.ebda.os.optjob.plist"
printf 'optjob\tops/launchd/com.ebda.os.optjob.plist\toptin=OS_OPT_TEST\n' >> "$F/os/launchd/mac-local.list"
run_dw() { env HOME="$T/home" OS_STATE_DIR="$T/state" OS_PROJECTS_DIR="$T/home/Desktop/projects" OS_ORGS=Ebda-AI-Studio OS_HOME="$F" OS_LAUNCHD_PREFIX=com.ebda.os EBDA_OS_LOCAL_ENV="$T/none.env" "$@" bash "$OPS/drift-watch.sh" >"$T/out2" 2>&1; }
run_dw
grep -q 'com.ebda.os.optjob' "$T/out2" && fail "opt-in job reported although not opted in" || pass "opt-in job not expected without its flag (must not fire)"
grep -q 'TEMPLATE-MISSING' "$T/out2" && fail "flag column read as part of the template path" || pass "flag column is not part of the template path"
run_dw OS_OPT_TEST=1
grep -q 'PLIST-MISSING: com.ebda.os.optjob' "$T/out2" && pass "opted-in job that is not installed is reported (must fire)" || { fail "opted-in job not reported"; cat "$T/out2"; }
# ONE-TRUTH-1222: the weekly job runs the rule-source check. Must fire: a lower file with another value. Must not fire once it is fixed.
S="$T/home/.claude"; mkdir -p "$T/home/Desktop/projects/app"
printf '%s\n' '- CI runs on GitHub-hosted runners; merge ONLY via the gate; stamp carrying is OFF.' '<!-- POLICY:BEGIN -->' 'ask.other=default' 'team.builders=nocap' \
  'team.verifiers=nocap' 'pr.softcap=nocap' '<!-- POLICY:END -->' '## 1. a' '## 2. b' '## 3. c' '## 4. d' > "$S/CLAUDE.md"
export RULES_SOURCE_MIN=60; mkdir -p "$S/scripts/lib"; cp "$OPS/sync-agents-md.sh" "$S/scripts/"; cp "$OPS/lib/rules-source.py" "$S/scripts/lib/"
echo 'Soft cap: 25 open PRs per repo.' > "$T/home/Desktop/projects/app/CLAUDE.md"
run_dw
grep -q 'RULES: CONFLICT \[pr-cap\].*app/CLAUDE.md:1' "$T/out2" && pass "a rule conflict is reported by the weekly job (must fire)" || { fail "rule conflict not reported"; cat "$T/out2"; }
echo '# app' > "$T/home/Desktop/projects/app/CLAUDE.md"; run_dw
grep -q 'RULES: CONFLICT' "$T/out2" && fail "conflict still reported after the fix" || pass "no conflict once the file is fixed (must not fire)"
# a rule check that fails without a DRIFT/FAIL row, or ends 0 without its result line, is reported (must fire)
W="$T/dw"; mkdir -p "$W"; cp -R "$OPS/lib" "$W/"; cp "$OPS/drift-watch.sh" "$W/"
for body in 'exit 1' 'exit 0' 'echo boom; exit 3'; do
  echo "$body" > "$W/agents-sync-check.sh"
  env HOME="$T/home" OS_STATE_DIR="$T/state" OS_PROJECTS_DIR="$T/home/Desktop/projects" OS_ORGS=Ebda-AI-Studio OS_HOME="$F" OS_LAUNCHD_PREFIX=com.ebda.os EBDA_OS_LOCAL_ENV="$T/none.env" bash "$W/drift-watch.sh" >"$T/out3" 2>&1
  grep -q 'RULES: agents-sync-check.sh gave no usable answer' "$T/out3" && pass "rule check '$body' is reported (must fire)" || { fail "rule check '$body' counted as clean"; cat "$T/out3"; }
done
echo "drift-watch-paths: $_pass passed, $_fail failed"
[ "$_fail" = 0 ]
