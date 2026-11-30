#!/usr/bin/env bash
# handoff-lint.sh (canon M08): a complete handoff passes; each missing section/field, an empty section and a stop-file-less detached loop fails.
# Usage: bash os/tests/handoff-lint.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
L="$ROOT/os/ops/handoff-lint.sh"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
good() { cat <<'E'
# Handoff - x
## Goal
ship the visual gate
## Current state
branch feat/x, PR 216 open
## Done
- gate + tests
## In progress
- nothing
## Left to do
- merge via the gate
- Queue state: 216 queued behind 214
- Running agents: none
- Detached loops: drain.sh pid 4242, stop: /tmp/drain.stop
- Next action: run ops/merge-gate.sh 216
E
}
expect() { # expect <label> <want-rc> <grep-pattern|-> <file>
  out="$(bash "$L" "$4" 2>&1)"; rc=$?
  { [ "$rc" = "$2" ] && { [ "$3" = - ] || grep -q "$3" <<<"$out"; }; } && ok "$1" || no "$1 (rc=$rc): $out"
}
good > "$T/good.md";                                              expect "a complete handoff passes" 0 "ok" "$T/good.md"
good | sed 's/^## In progress/## Doing/' > "$T/s.md";             expect "missing section named" 1 'missing section "## In progress"' "$T/s.md"
good | sed '/^- stop/d;/^- gate + tests/d' > "$T/e.md";           expect "an empty section is flagged" 1 'section "## Done" is empty' "$T/e.md"
for fld in "Queue state" "Running agents" "Detached loops" "Next action"; do
  good | grep -v "^- $fld:" > "$T/m.md";                          expect "missing field $fld" 1 "missing or empty field \"$fld:\"" "$T/m.md"
done
good | sed 's/^- Next action:.*/- Next action: <what next>/' > "$T/ph.md"; expect "a placeholder field is flagged" 1 'Next action' "$T/ph.md"
good | sed 's/, stop: .*//' > "$T/nl.md";                         expect "a detached loop without a stop file fails" 1 "no stop file" "$T/nl.md"
good | sed 's/^- Detached loops:.*/- Detached loops: none/' > "$T/nn.md"; expect "Detached loops: none passes" 0 "ok" "$T/nn.md"
good | sed 's/^- Detached loops:.*/- **Detached loops:** loop.sh (stop file: ~\/.claude\/stop\/loop)/' > "$T/b.md"; expect "bold label + 'stop file:' form passes" 0 "ok" "$T/b.md"
expect "a missing file is exit 2" 2 "no handoff file" "$T/nope.md"
# the shipped template alone (all comments) must FAIL: an untouched handoff is not a handoff
awk '/^## Goal/{p=1} p' "$ROOT/os/ops/handoff.sh" | sed -n '1,16p' | grep -v '^EOF' > "$T/tpl.md"
expect "the untouched template fails" 1 "is empty" "$T/tpl.md"
echo "handoff-lint: $p passed, $f failed"
[ "$f" -eq 0 ]
