#!/usr/bin/env bash
# Test for policy-get.sh. Run: bash os/ops/tests/policy-get.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/src.md" <<'MD'
# rules
- some bullet pr.softcap=999 (outside the block: must be ignored)
<!-- POLICY:BEGIN (machine-readable) -->
ask.money=ahmad
ask.design=ahmad
ask.team-shape=default   # decided once: TEAM-SHAPE-1216
pr.softcap=25
 team.builders=3
<!-- POLICY:END -->
tail
MD
export POLICY_SRC="$T/src.md"
fail=0; n=0
eq() { n=$((n + 1)); [ "$1" = "$2" ] || { echo "FAIL $3 (got '$1', want '$2')"; fail=$((fail + 1)); }; }
eq "$(bash "$HERE/policy-get.sh" pr.softcap)" 25 "value from the block, not from outside it"
eq "$(bash "$HERE/policy-get.sh" team.builders)" 3 "leading space trimmed"
eq "$(bash "$HERE/policy-get.sh" nope 7)" 7 "default for a missing key"
bash "$HERE/policy-get.sh" nope >/dev/null 2>&1; eq "$?" 1 "missing key without default exits 1"
eq "$(bash "$HERE/policy-get.sh" --ask money)" ask "money asks"
eq "$(bash "$HERE/policy-get.sh" --ask team-shape)" default "decided class takes the default"
eq "$(bash "$HERE/policy-get.sh" --ask unknown-thing)" ask "unknown class asks (fail safe)"
eq "$(POLICY_SRC=/nonexistent bash "$HERE/policy-get.sh" --ask money)" ask "missing source asks (fail safe)"
eq "$(bash "$HERE/policy-get.sh" --list | wc -l | tr -d ' ')" 5 "list shows 5 keys"
eq "$(bash "$HERE/policy-get.sh" ask.team-shape)" default "trailing comment stripped"
if [ "$fail" -eq 0 ]; then echo "policy-get.test: PASS ($n checks)"; else echo "policy-get.test: FAIL ($fail of $n)"; exit 1; fi
