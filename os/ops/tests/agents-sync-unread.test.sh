#!/usr/bin/env bash
# agents-sync-check.sh: an agent-dispatch.sh it cannot read is a check that did not run, never "inherits". Made-up files only.
# Run: bash os/ops/tests/agents-sync-unread.test.sh
set -u
S="$(cd "$(dirname "$0")/.." && pwd)/agents-sync-check.sh"
T="$(mktemp -d)"; trap 'chmod -R u+rwx "$T"; rm -rf "$T"' EXIT
[ "$(id -u)" != 0 ] || { echo "agents-sync-unread.test: SKIP (root reads everything)"; exit 0; }
AD="$T/fdn/os/ops/agent-dispatch.sh"
mkdir -p "$T/home/.claude" "${AD%/*}"
printf '# made-up rules\n' > "$T/home/.claude/CLAUDE.md"
printf '#!/bin/sh\nexit 0\n' > "$T/sync.sh"
export HOME="$T/home" EBDA_OS_LOCAL_ENV=/dev/null OS_PROJECTS_DIR="$T/none"
fail=0
run() { out="$(AGC_HOME="$T/home" AGC_SYNC="$T/sync.sh" AGC_FDN="$T/fdn" AGC_DECISIONS='' bash "$S" --fresh 2>&1)"; rc=$?; line="$(grep 'os agent-dispatch.sh' <<< "$out")"; }
bad() { echo "FAIL $1 (rc=$rc)"; printf '%s\n' "$out"; fail=$((fail + 1)); }

printf 'claude -p "$prompt"\n' > "$AD"; run
grep -q '^OK ' <<< "$line" || bad "a readable clean dispatcher is OK"
printf 'claude -p --setting-sources project "$prompt"\n' > "$AD"; run
grep -q '^DRIFT ' <<< "$line" || bad "a dispatcher that drops user settings is DRIFT"
printf 'echo no model call here\n' > "$AD"; run
grep -q '^OK ' <<< "$line" || bad "a dispatcher with no call line is OK"
chmod 000 "$AD"; run
grep -q '^FAIL ' <<< "$line" || bad "an unreadable dispatcher must be FAIL"
[ "$rc" = 3 ] || bad "a check that could not run exits 3"

if [ "$fail" = 0 ]; then echo "agents-sync-unread.test: PASS"; else echo "agents-sync-unread.test: FAIL ($fail)"; exit 1; fi
