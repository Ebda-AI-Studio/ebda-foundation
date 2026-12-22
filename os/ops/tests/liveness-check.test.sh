#!/usr/bin/env bash
# Test for heartbeat.sh + liveness-check.sh. Run: bash os/ops/tests/liveness-check.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HEARTBEAT_DIR="$T"
NOW=2000000000; export LIVENESS_NOW=$NOW
fail=0; n=0
ago() { # file minutes: set mtime to NOW - minutes
  python3 -I -c 'import os,sys; t=int(sys.argv[2])-int(sys.argv[3])*60; os.utime(sys.argv[1],(t,t))' "$1" "$NOW" "$2"
}
hb() { bash "$HERE/heartbeat.sh" "$@"; }
run() { out="$(bash "$HERE/liveness-check.sh" "$@")"; rc=$?; }
chk() { n=$((n + 1)); [ "$1" = "$2" ] || { echo "FAIL $3 (got '$1', want '$2')"; fail=$((fail + 1)); }; }
has() { n=$((n + 1)); printf '%s' "$out" | grep -qE -- "$1" || { echo "FAIL $2 (missing: $1)"; fail=$((fail + 1)); }; }
hasnt() { n=$((n + 1)); printf '%s' "$out" | grep -qE -- "$1" && { echo "FAIL $2 (unexpected: $1)"; fail=$((fail + 1)); }; }

# heartbeat.sh writes the file + a note; bad names are refused
hb S1 builder7 "pushing step 3"; n=$((n + 1)); grep -q "pushing step 3" "$T/S1-builder7.heartbeat" || { echo "FAIL heartbeat note"; fail=$((fail + 1)); }
bash "$HERE/heartbeat.sh" 'a/b' x 2>/dev/null; chk "$?" 2 "bad session refused"

# all four lanes fresh -> ok
hb S1 builder1; hb S1 browser-verifier; hb S1 evidence-verifier; hb S1 reviewer
for f in "$T"/S1-*.heartbeat; do ago "$f" 2; done
run --session S1; chk "$rc" 0 "all fresh rc"; has 'liveness: ok \(4 role families live\)' "all fresh text"

# a builder silent 20 min while another builder is fresh: SILENT, but the builder lane is not idle
ago "$T/S1-builder7.heartbeat" 20
run --session S1; chk "$rc" 1 "silent rc"; has 'SILENT S1-builder7: no heartbeat for 20 min' "silent line"; hasnt 'IDLE builder' "builder lane not idle"

# browser verifier last seen 12 min ago: idle (> 10) but not silent (<= 15)
ago "$T/S1-browser-verifier.heartbeat" 12
run --session S1; has 'IDLE browser-verifier: newest heartbeat 12 min old' "idle line"; hasnt 'SILENT S1-browser' "not silent yet"

# a role with no file at all is idle; "done" does not count as live; stale (>12h) ignored
rm "$T/S1-reviewer.heartbeat"
hb S1 evidence-verifier "done" "all rows proven"; ago "$T/S1-evidence-verifier.heartbeat" 1
run --session S1; has 'IDLE reviewer: no live agent' "missing reviewer idle"; has 'IDLE evidence-verifier: no live agent' "done is not live"
hb S2 builder9; ago "$T/S2-builder9.heartbeat" 900
run --session S2 --roles builder; has 'IDLE builder: no live agent' "stale ignored"

# other session's heartbeats do not leak in
run --session S9 --roles builder; has 'IDLE builder' "session filter"

if [ "$fail" -eq 0 ]; then echo "liveness-check.test: PASS ($n checks)"; else echo "liveness-check.test: FAIL ($fail of $n)"; exit 1; fi
