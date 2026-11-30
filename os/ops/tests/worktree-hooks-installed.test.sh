#!/usr/bin/env bash
# A worktree whose repo declares core.hooksPath=.husky/_ must END with working hooks, or the tools say so LOUDLY.
# 2026-11-30: an ebda-store worktree had the shared hooksPath but no .husky/_ dir, git ran NO pre-push, three pushes went out
# ungated. Covers hooks-installed-check.sh, wt-deps.sh (clone, already-populated, hook mode, unrepairable) and new-task-worktree.sh.
# A fake `npm ci` + fake `husky` stand in for the real ones; a pre-push sentinel proves the hook actually EXECUTES.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OPS="$HERE/.."
# shellcheck source=../test-git-env.sh
. "$OPS/test-git-env.sh"; clean_git_env
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
TMP="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"; mkdir -p "$HOME"; export PROJECTS_ROOT="$HOME/Desktop/projects"
export OS_SSD_ROOT="$TMP/no-ssd" WT_DEPS_CACHE="$TMP/cache" WT_MIN_FREE_GB=0
export SENT="$TMP/sentinel"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/npm" <<'FAKE'
#!/usr/bin/env bash
[ "$1" = ci ] || exit 0
mkdir -p node_modules/.bin node_modules/husky
echo '{"name":"husky","version":"9.1.7"}' > node_modules/husky/package.json
cat > node_modules/.bin/husky <<'H'
#!/bin/sh
d="${1:-.husky}"; git config core.hooksPath "$d/_"; mkdir -p "$d/_"; echo '*' > "$d/_/.gitignore"
printf '#!/usr/bin/env sh\ns=$(dirname "$(dirname "$0")")/$(basename "$0")\n[ -f "$s" ] || exit 0\nsh -e "$s" "$@"\n' > "$d/_/h"
for n in pre-commit pre-push commit-msg; do printf '#!/usr/bin/env sh\n. "$(dirname "$0")/h"\n' > "$d/_/$n"; done
chmod +x "$d"/_/*
H
chmod +x node_modules/.bin/husky
FAKE
chmod +x "$TMP/bin/npm"; export PATH="$TMP/bin:$PATH"

mkrepo(){  # $1 = repo dir (a husky repo with a tracked pre-push that writes the sentinel)
  sandbox_git_init "$1" || exit 1
  mkdir -p "$1/.husky"
  echo '{"name":"demo","devDependencies":{"husky":"9.1.7"}}' > "$1/package.json"; echo '{"lockfileVersion":3}' > "$1/package-lock.json"
  printf 'node_modules\n.husky/_\n' > "$1/.gitignore"
  printf '#!/usr/bin/env sh\ntouch "$SENT"\n' > "$1/.husky/pre-push"; chmod +x "$1/.husky/pre-push"
  sandbox_git "$1" remote add origin https://github.com/Whisky-11/demo.git
  sandbox_git "$1" add package.json package-lock.json .gitignore .husky/pre-push
  sandbox_git "$1" commit -q -m init
  sandbox_git "$1" config core.hooksPath .husky/_
}
sentinel(){ rm -f "$SENT"; ( cd "$1" && git hook run --ignore-missing pre-push </dev/null >/dev/null 2>&1 ); [ -f "$SENT" ] && echo fired || echo silent; }
R="$PROJECTS_ROOT/Whisky-11/internal-projects/demo"; mkrepo "$R"
( cd "$R" && npm ci >/dev/null 2>&1 && node_modules/.bin/husky >/dev/null 2>&1 )     # the root checkout: hooks installed
mkwt(){ sandbox_git "$R" worktree add -q "$TMP/$1" -b "$1" >/dev/null 2>&1; echo "$TMP/$1"; }

# 1. the check: missing dir fails loud, with a one-line reason and the repair command
W0="$(mkwt w0)"
out="$("$OPS/hooks-installed-check.sh" "$W0" 2>&1)"; rc=$?
ok "check: declared hooksPath, no dir -> exit 1" "$rc" "1"
ok "check: reason names the missing dir + the fix" "$(printf '%s' "$out" | grep -c 'does not exist.*wt-deps.sh')" "1"
ok "check: reason is ONE line" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" "1"
ok "baseline: the broken worktree runs NO hook (the original defect)" "$(sentinel "$W0")" "silent"
mkdir -p "$W0/.husky/_"
ok "check: dir present but pre-push missing -> exit 1" "$("$OPS/hooks-installed-check.sh" "$W0" >/dev/null 2>&1; echo $?)" "1"
printf '#!/bin/sh\n' > "$W0/.husky/_/pre-push"
ok "check: pre-push not executable -> exit 1" "$("$OPS/hooks-installed-check.sh" "$W0" >/dev/null 2>&1; echo $?)" "1"
echo x > "$W0/.husky/_/h"; chmod +x "$W0/.husky/_/pre-push"
ok "check: complete husky dir -> exit 0" "$("$OPS/hooks-installed-check.sh" "$W0" >/dev/null 2>&1; echo $?)" "0"
ok "check: not a git dir -> exit 2" "$("$OPS/hooks-installed-check.sh" "$TMP/bin" >/dev/null 2>&1; echo $?)" "2"

# 2. no-op for repos without a repo-level hooksPath, and for a non-husky custom dir
NH="$TMP/nohusky"; sandbox_git_init "$NH"
ok "check: repo with no hooksPath -> exit 0 (no-op)" "$("$OPS/hooks-installed-check.sh" "$NH" >/dev/null 2>&1; echo $?)" "0"
sandbox_git "$NH" config core.hooksPath .githooks; mkdir -p "$NH/.githooks"
ok "check: non-husky hooksPath with its dir -> exit 0" "$("$OPS/hooks-installed-check.sh" "$NH" >/dev/null 2>&1; echo $?)" "0"
rm -rf "$NH/.githooks"
ok "check: non-husky hooksPath, dir missing -> exit 1" "$("$OPS/hooks-installed-check.sh" "$NH" >/dev/null 2>&1; echo $?)" "1"
NP="$TMP/nopkg"; sandbox_git_init "$NP"; echo '{"name":"x"}' > "$NP/package.json"; echo '{}' > "$NP/package-lock.json"
ok "wt-deps on a repo without husky/hooksPath succeeds (no-op)" "$(bash "$OPS/wt-deps.sh" "$NP" >/dev/null 2>&1; echo $?)" "0"

# the cache scenarios need APFS clonefile
probe="$TMP/probe.a"; echo x > "$probe"
if ! cp -c "$probe" "$TMP/probe.b" 2>/dev/null; then
  echo "SKIP: wt-deps scenarios (no clonefile on this filesystem)"
  echo "---"; echo "worktree-hooks-installed: $pass passed, $fail failed (cache scenarios skipped)"; [ "$fail" = 0 ]; exit $?
fi

# 3. wt-deps, cache MISS: installs, then re-arms husky; the hook fires
W1="$(mkwt w1)"; bash "$OPS/wt-deps.sh" "$W1" >"$TMP/o1" 2>&1; rc=$?
ok "miss: wt-deps exits 0" "$rc" "0"
ok "miss: hooks check passes" "$("$OPS/hooks-installed-check.sh" "$W1" >/dev/null 2>&1; echo $?)" "0"
ok "miss: pre-push hook EXECUTES" "$(sentinel "$W1")" "fired"
# 4. cache HIT + clone path
W2="$(mkwt w2)"; bash "$OPS/wt-deps.sh" "$W2" >"$TMP/o2" 2>&1
ok "hit: pre-push hook EXECUTES" "$(sentinel "$W2")" "fired"
# 5. HOOK MODE (never runs dependency code): hooks dir cloned from the root checkout instead
W3="$(mkwt w3)"; WT_TRUST_ROOT="$TMP" WT_DEPS_HOOK=1 bash "$OPS/wt-deps.sh" "$W3" >"$TMP/o3" 2>&1; rc=$?
ok "hook mode: exits 0" "$rc" "0"
ok "hook mode: said it cloned the hooks dir (did not run husky)" "$(grep -c 'cloned from the main checkout' "$TMP/o3")" "1"
ok "hook mode: pre-push hook EXECUTES" "$(sentinel "$W3")" "fired"
# 6. already-populated node_modules (the early-exit path that used to skip the re-arm)
W4="$(mkwt w4)"; bash "$OPS/wt-deps.sh" "$W4" >/dev/null 2>&1; rm -rf "$W4/.husky/_"
bash "$OPS/wt-deps.sh" "$W4" >"$TMP/o4" 2>&1
ok "populated: repaired on re-run, hook EXECUTES" "$(sentinel "$W4")" "fired"
# 7. relocated worktree path: relative hooksPath still resolves
sandbox_git "$R" worktree move "$W4" "$TMP/moved-w4" >/dev/null 2>&1
ok "relocated: check passes at the new path" "$("$OPS/hooks-installed-check.sh" "$TMP/moved-w4" >/dev/null 2>&1; echo $?)" "0"
ok "relocated: pre-push hook EXECUTES" "$(sentinel "$TMP/moved-w4")" "fired"
# 8. unrepairable: no husky binary and no source dir in the root -> wt-deps REFUSES success
W5="$(mkwt w5)"; mkdir -p "$W5/node_modules/x"; echo '{"name":"x"}' > "$W5/node_modules/x/package.json"
mv "$R/.husky/_" "$TMP/_stash"
bash "$OPS/wt-deps.sh" "$W5" >"$TMP/o5" 2>&1; rc=$?
ok "unrepairable: wt-deps exits non-zero" "$([ "$rc" != 0 ] && echo yes || echo no)" "yes"
ok "unrepairable: says it refuses to report success" "$(grep -c 'NOT installed.*refusing to report success' "$TMP/o5")" "1"
mv "$TMP/_stash" "$R/.husky/_"

# 8b. SECURITY (WT-HOOKS-1 hold): a hostile core.hooksPath / symlink must never make a repair write OUTSIDE the worktree.
# Every case runs in HOOK MODE (the clone path = rm -rf + cp -R). The sentinel dir + file must survive untouched, the repair
# must be skipped with a warning, and wt-deps must then fail loud (exit non-zero) instead of reporting success.
mk_sentinel(){ rm -rf "$1"; mkdir -p "$1/_"; echo keep > "$1/_/keep"; echo keep > "$1/keep"; }
sent_ok(){ [ "$(cat "$1/_/keep" 2>/dev/null)" = keep ] && [ "$(cat "$1/keep" 2>/dev/null)" = keep ] && echo intact || echo DAMAGED; }
unsafe_case(){  # $1=label  $2=hooksPath to set  $3=prep fn run with worktree dir after a good install
  local w; w="$(mkwt "u-$1")"; bash "$OPS/wt-deps.sh" "$w" >/dev/null 2>&1
  mk_sentinel "$TMP/outside"; mk_sentinel "$TMP/outside2"
  "$3" "$w"
  sandbox_git "$R" config core.hooksPath "$2"
  WT_TRUST_ROOT="$TMP" WT_DEPS_HOOK=1 bash "$OPS/wt-deps.sh" "$w" >"$TMP/ou-$1" 2>&1; local rc=$?
  sandbox_git "$R" config core.hooksPath .husky/_
  ok "unsafe $1: outside sentinel untouched" "$(a="$(sent_ok "$TMP/outside")"; b="$(sent_ok "$TMP/outside2")"; [ "$a$b" = intactintact ] && echo intact || echo DAMAGED)" "intact"
  ok "unsafe $1: SKIPPED warning present" "$([ "$(grep -c 'SKIPPED' "$TMP/ou-$1")" -ge 1 ] && echo y || echo n)" "y"
  ok "unsafe $1: wt-deps fails loud" "$([ "$rc" != 0 ] && echo y || echo n)" "y"
}
prep_none(){ :; }
prep_link_husky(){ rm -rf "$1/.husky"; ln -s "$TMP/outside2" "$1/.husky"; }
prep_link_us(){ rm -rf "$1/.husky/_"; ln -s "$TMP/outside/_" "$1/.husky/_"; }
unsafe_case dotdot "../outside/_" prep_none
unsafe_case abs "$TMP/outside/_" prep_none
unsafe_case linkhusky ".husky/_" prep_link_husky
unsafe_case linkunderscore ".husky/_" prep_link_us
ok "unsafe: symlinked .husky/_ still a link (never followed or replaced)" "$([ -L "$TMP/u-linkunderscore/.husky/_" ] && echo y || echo n)" "y"
# 8c. a non-.husky/_ hooksPath with its dir missing: a husky that (like the real one) writes core.hooksPath must NEVER run
wg="$(mkwt wg)"; bash "$OPS/wt-deps.sh" "$wg" >/dev/null 2>&1
sandbox_git "$R" config core.hooksPath .githooks
bash "$OPS/wt-deps.sh" "$wg" >"$TMP/og" 2>&1; rc=$?
ok "custom hooksPath: shared core.hooksPath unchanged" "$(sandbox_git "$R" config --local --get core.hooksPath)" ".githooks"
ok "custom hooksPath: nothing created" "$([ ! -e "$wg/.githooks" ] && [ ! -e "$wg/_" ] && echo y || echo n)" "y"
ok "custom hooksPath: wt-deps fails loud" "$([ "$rc" != 0 ] && echo y || echo n)" "y"
sandbox_git "$R" config core.hooksPath .husky/_
# 8d. husky dispatcher h missing -> check fails
wh="$(mkwt wh)"; bash "$OPS/wt-deps.sh" "$wh" >/dev/null 2>&1; rm -f "$wh/.husky/_/h"
ok "check: _/h missing -> exit 1" "$("$OPS/hooks-installed-check.sh" "$wh" >/dev/null 2>&1; echo $?)" "1"
GUARD="$OPS/lib/hooks-path-guard.sh"; . "$GUARD"
ok "guard: sane relative path ok" "$(hooks_path_write_ok "$TMP/w1" .husky/_ 2>/dev/null; echo $?)" "0"
ok "guard: sibling-prefix escape refused" "$(mkdir -p "$TMP/w1-evil"; ln -sfn "$TMP/w1-evil" "$TMP/w1/lnk"; hooks_path_write_ok "$TMP/w1" lnk/_ 2>/dev/null; echo $?)" "1"; rm -f "$TMP/w1/lnk"

# 9. new-task-worktree.sh: ends with working hooks; refuses success when it cannot
sandbox_git "$R" remote set-url origin "$TMP/origin.git"; git init -q --bare -b main "$TMP/origin.git"
sandbox_git "$R" branch -M main; sandbox_git "$R" push -q origin main; sandbox_git "$R" fetch -q; sandbox_git "$R" remote set-head origin main >/dev/null 2>&1
bash "$OPS/new-task-worktree.sh" demo feat/ok >"$TMP/n1" 2>&1; rc=$?
NW="$PROJECTS_ROOT/_worktrees/demo__feat-ok"
ok "new-task-worktree: exits 0 with hooks installed" "$rc" "0"
ok "new-task-worktree: pre-push hook EXECUTES" "$(sentinel "$NW")" "fired"
WT_SKIP_DEPS=1 bash "$OPS/new-task-worktree.sh" demo feat/skipdeps >"$TMP/n2" 2>&1; rc=$?
ok "new-task-worktree with deps skipped + no hooks dir: exits non-zero" "$([ "$rc" != 0 ] && echo yes || echo no)" "yes"
ok "new-task-worktree: says do NOT push" "$(grep -c 'do NOT push' "$TMP/n2")" "1"
echo "---"; echo "worktree-hooks-installed: $pass passed, $fail failed"; [ "$fail" = 0 ]
