#!/usr/bin/env bash
# always-loaded-cap: a file one byte over its cap fails, at the cap passes, notify is once a day, the files are never edited.
set -uo pipefail
. "$(dirname "$0")/lib-canon-guards.sh" always-loaded-cap.sh
S="$OPS/always-loaded-cap.sh"
MEM="$HOME/.claude/projects/$(printf '%s' "$HOME" | tr / -)/memory/MEMORY.md"; mkdir -p "$(dirname "$MEM")"
export ALWAYS_LOADED_CAP_CLAUDE=100 ALWAYS_LOADED_CAP_MEMORY=200 ALWAYS_LOADED_CAP_REPO=50
head -c 100 /dev/zero | tr '\0' a > "$HOME/.claude/CLAUDE.md"
head -c 200 /dev/zero | tr '\0' a > "$MEM"
mkdir -p "$OS_PROJECTS_DIR/biz/internal-projects/r1" "$OS_PROJECTS_DIR/_worktrees/x" "$OS_PROJECTS_DIR/biz/internal-projects/r1/node_modules/p"
head -c 50 /dev/zero | tr '\0' a > "$OS_PROJECTS_DIR/biz/internal-projects/r1/CLAUDE.md"
head -c 999 /dev/zero | tr '\0' a > "$OS_PROJECTS_DIR/_worktrees/x/CLAUDE.md"          # worktree copy: ignored
head -c 999 /dev/zero | tr '\0' a > "$OS_PROJECTS_DIR/biz/internal-projects/r1/node_modules/p/CLAUDE.md"   # dependency: ignored

out="$(bash "$S" 2>&1)"; rc=$?
ok "1 every file exactly AT its cap passes (rc 0)" "$rc" "0"
ok "1b three files measured (worktree + node_modules copies ignored)" "$(printf '%s' "$out" | grep -c '^ok ')" "3"
ok "1c ignored folders are pruned, not walked (Stop hook, median 37 s)" "$(grep -c -- '-prune -o -name CLAUDE.md -type f -print' "$S")" "1"
ALWAYS_LOADED_CAP_REPO=1 ALWAYS_LOADED_PENDING="$OS_PROJECTS_DIR/biz/internal-projects/r1/CLAUDE.md" bash "$S" >/dev/null 2>&1; ok "1d a file with a pending trim PR only warns" "$?" "0"

printf a >> "$HOME/.claude/CLAUDE.md"
out="$(bash "$S" 2>&1)"; rc=$?
ok "2 global CLAUDE.md one byte over the cap fails (rc 1)" "$rc" "1"
ok "2b message names the file and the sizes" "$(printf '%s' "$out" | grep -c "OVER .*CLAUDE.md: 101 bytes, cap 100")" "1"
head -c 100 /dev/zero | tr '\0' a > "$HOME/.claude/CLAUDE.md"

printf a >> "$MEM"; out="$(bash "$S" 2>&1)"; rc=$?
ok "3 MEMORY.md over its cap fails" "$rc.$(printf '%s' "$out" | grep -c 'OVER .*MEMORY.md')" "1.1"
head -c 200 /dev/zero | tr '\0' a > "$MEM"

printf a >> "$OS_PROJECTS_DIR/biz/internal-projects/r1/CLAUDE.md"; out="$(bash "$S" 2>&1)"; rc=$?
ok "4 a repo CLAUDE.md over the repo cap fails" "$rc.$(printf '%s' "$out" | grep -c 'OVER .*r1/CLAUDE.md')" "1.1"
ALWAYS_LOADED_CAP_REPO=60 bash "$S" >/dev/null 2>&1; ok "4b the repo cap is configurable" "$?" "0"
ALWAYS_LOADED_CAP_REPO=60 ALWAYS_LOADED_EXTRA="$T/extra.md:5" bash "$S" >/dev/null 2>&1; ok "4c a missing extra file is skipped" "$?" "0"
echo "123456" > "$T/extra.md"; ALWAYS_LOADED_CAP_REPO=60 ALWAYS_LOADED_EXTRA="$T/extra.md:5" bash "$S" >/dev/null 2>&1; ok "4d an extra file over its cap fails" "$?" "1"

before="$(cat "$HOME/.claude/CLAUDE.md" "$MEM" | cksum)"
: > "$NOTIFY_LOG"
bash "$S" --notify >/dev/null 2>&1; bash "$S" --notify >/dev/null 2>&1
ok "5 --notify sends exactly one Telegram per day while over" "$(notifies)" "1"
ok "5b --notify still exits 1 (reports, caller decides to block)" "$(bash "$S" --notify >/dev/null 2>&1; echo $?)" "1"
ok "5c the guard never edits the files" "$(cat "$HOME/.claude/CLAUDE.md" "$MEM" | cksum)" "$before"
ok "5d the status is recorded for the OS" "$(grep -c '"ok": "warn"' "$HOME/.whisky-os-state/always-loaded-cap-status.json")" "1"

# wiring: selftest + memory pipeline call it (a guard nobody runs is no guard)
ok "6 os-selftest runs it" "$(grep -c 'cap_out=.*always-loaded-cap.sh' "$OPS_SRC/os-selftest.sh")" "1"
ok "6b memory pipeline runs it" "$(grep -c 'always-loaded-cap.sh' "$OPS_SRC/update-memory-pipeline.sh")" "1"
finish
