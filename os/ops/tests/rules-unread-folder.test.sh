#!/usr/bin/env bash
# rules-contradiction-check.py: a folder it cannot list is reported as unread, never silently left out. Made-up files only.
# Run: bash os/ops/tests/rules-unread-folder.test.sh
set -u
C="$(cd "$(dirname "$0")/.." && pwd)/rules-contradiction-check.py"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T"; rm -rf "$T"' EXIT
[ "$(id -u)" != 0 ] || { echo "rules-unread-folder.test: SKIP (root reads everything)"; exit 0; }
mkdir -p "$T/home/.claude" "$T/projects/private"
printf '# made-up rules\n' > "$T/home/.claude/CLAUDE.md"
printf 'nothing here\n' > "$T/projects/private/AGENTS.md"
fail=0
bad() { echo "FAIL $1"; printf '%s\n' "$out"; fail=$((fail + 1)); }
run() { out=$(RCC_HOME="$T/home" OS_PROJECTS_DIR="$T/projects" OS_ORG="" OS_HOME="" python3 -I "$C" 2>&1); rc=$?; }

# the made-up CLAUDE.md states no values, so the exit code is 2 anyway: the count in the summary is what proves each case
unread() { grep -q "^rules-contradiction-check: .*, $1 unread$" <<< "$out"; }

run
! grep -q '^UNREAD' <<< "$out" && unread 0 || bad "a readable tree reported as unread"
chmod 000 "$T/projects/private"; run
grep -q '^UNREAD .*projects/private' <<< "$out" && unread 1 || bad "a closed folder is not named and counted"
[ "$rc" = 2 ] || bad "a closed folder must exit 2, got $rc"
chmod 444 "$T/projects/private"; run
grep -q '^UNREAD .*private/AGENTS.md' <<< "$out" && unread 1 || bad "a folder that lists but cannot be entered hides its file"
chmod 700 "$T/projects/private"; chmod 000 "$T/projects"; run
grep -q '^UNREAD .*projects' <<< "$out" && unread 1 || bad "a closed project root is not named and counted"
chmod 700 "$T/projects"; mv "$T/projects" "$T/moved"; run
grep -q '^UNREAD .*projects' <<< "$out" && unread 1 || bad "a project root that is set but missing is not named and counted"
out=$(RCC_HOME="$T/home" OS_PROJECTS_DIR="" OS_ORG="" OS_HOME="" python3 -I "$C" 2>&1)
unread 0 || bad "an empty project setting is a skip, not an unread"

if [ "$fail" = 0 ]; then echo "rules-unread-folder.test: PASS"; else echo "rules-unread-folder.test: FAIL ($fail)"; exit 1; fi
