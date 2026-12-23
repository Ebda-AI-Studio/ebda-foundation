#!/usr/bin/env bash
# Test for cycle-status.sh with stubbed gh, register-count and notify. Run: bash os/ops/tests/cycle-status.test.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home" HEARTBEAT_DIR="$T/hb" AP_QUEUE="$T/queue.md" GH_BIN="$T/gh" NOTIFY_BIN="$T/notify" STATUS_REPOS="o/store o/fdn" CASE="$T"
mkdir -p "$HOME/.claude/handoff" "$T/hb"
: > "$AP_QUEUE"
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  api) echo 2 ;;
  pr) cat "$CASE/prs.json" ;;
esac
STUB
# the two hygiene readers, stubbed to a complete answer
cat > "$T/dead" <<'STUB'
#!/usr/bin/env bash
echo "dry run: 0 dead of 0 waiting runs in $1"
STUB
cat > "$T/stuck" <<'STUB'
#!/usr/bin/env bash
echo "conflicts with main (GitHub starts no CI): none"; echo "no CI run after 10 min: none"
STUB
cat > "$T/notify" <<'STUB'
#!/usr/bin/env bash
cat > "$CASE/notified.txt"; echo "$*" > "$CASE/notified.args"
STUB
cat > "$T/regcount.py" <<'PY'
import os
print("TOTAL 10 · LIVE-VERIFIED 5")
print("STORE + shared, still open (Chat paused, CHAT-PAUSED-1): 4 · PARTIAL 2 · OPEN-PR 2")
print("OPEN-PR/IN PR rows 2 · REAL-OPEN 1 · ALL-MERGED " + os.environ.get("MERGED", "0") + " · CLOSED 0 · NO-REF 0")
print("open PRs with no register row: none")
if os.environ.get("MERGED", "0") != "0":
    print("REGISTER PR DRIFT: fix the rows above (register-pr-truth.py --rows)")
    raise SystemExit(3)
PY
chmod +x "$T/gh" "$T/notify" "$T/dead" "$T/stuck"
export REGISTER_COUNT_BIN="$T/regcount.py" DEAD_RUNS_BIN="$T/dead" PR_STUCK_BIN="$T/stuck" REGISTER_FILE="$T/register.md"
cat > "$T/register.md" <<'R'
**Status legend (this table):** x
| Item | Product | Status | Note |
|---|---|---|---|
| a \| b | Store | MERGED-NOT-VERIFIED-LIVE · 2026-12-22 v: x · was: MERGED-NOT-VERIFIED-LIVE · 2026-12-10 y · was PARTIAL · 2026-12-01 | n |
| c | Store | MERGED-NOT-VERIFIED-LIVE · 2026-12-20 y | n |
| d | Chat | MERGED-NOT-VERIFIED-LIVE · 2026-11-01 y | n |
| e | Store | LIVE-VERIFIED · 2026-12-21 · was: MERGED-NOT-VERIFIED-LIVE · 2026-11-01 | n |
R
cat > "$T/prs.json" <<'J'
[{"number":1,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"unit","status":"COMPLETED","conclusion":"SUCCESS"}]},
 {"number":2,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"unit","status":"COMPLETED","conclusion":"FAILURE"}]},
 {"number":3,"isDraft":true,"labels":[{"name":"needs-ahmad"}],"statusCheckRollup":[{"name":"unit","status":"IN_PROGRESS","conclusion":""}]},
 {"number":4,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"deploy-change label","status":"COMPLETED","conclusion":"FAILURE"},{"name":"unit","status":"COMPLETED","conclusion":"SUCCESS"}]},
 {"number":5,"isDraft":false,"labels":[],"statusCheckRollup":[]},
 {"number":6,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"deploy-change label","status":"COMPLETED","conclusion":"SUCCESS"}]},
 {"number":7,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"unit","status":"COMPLETED","conclusion":"CANCELLED"}]},
 {"number":8,"isDraft":false,"labels":[],"statusCheckRollup":[{"name":"CI","status":"COMPLETED","conclusion":"SKIPPED"}]}]
J
H="$T/h.md"
printf '# h\n## In progress\n- B1: a FOUND group\n- B2: rebase #1612\n## Left to do\n- #1619 needs Ahmad native approval\n- delete throwaway qa\n' > "$H"
fail=0; n=0
chk() { n=$((n + 1)); printf '%s' "$out" | grep -qE -- "$1" || { echo "FAIL $2 (missing: $1)"; echo "$out" | sed 's/^/   | /'; fail=$((fail + 1)); }; }
eq() { n=$((n + 1)); [ "$1" = "$2" ] || { echo "FAIL $3 (got '$1', want '$2')"; fail=$((fail + 1)); }; }

# clean register, no heartbeats -> exit 3 (liveness alarms), no drift
out="$(MERGED=0 bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"; rc=$?
eq "$rc" 3 "no drift but idle lanes -> rc 3"
chk '^register open \(store\+shared\): 4 · PARTIAL 2' "register counts line"
chk '^drift: none' "no drift line"
chk 'merge queue entries: store 2 · fdn 2' "queue entries"
chk 'store: 8 open · red 1 · green 2 · pending 2 · no checks 3 · draft 1' "red/green/pending (label-only failure is not red; zero checks, only skipped checks and a cancelled check are never green, M03)"
chk '^dead CI runs: store: dry run: 0 dead' "dead-runs line"
chk '^conflicts with main \(GitHub starts no CI\): none' "conflict line (details in pr-stuck.test.sh)"
chk '^no CI run after 10 min: none' "no-CI-run line"
chk 'running agents \(handoff h.md\): 2' "agents from the handoff"
chk 'IDLE builder' "idle lane shown"
chk 'waiting on Ahmad: 3 \(needs-ahmad PRs 2 · approvals via ap 0 · handoff items 1\)' "waiting on Ahmad"

# merged but unproven: counted from the register file, age from the start of the unbroken run; Chat rows left out
out="$(python3 -I "$HERE/unproven-rows.py" "$T/register.md" 2026-12-22)"
chk '^merged but unproven: 2 rows, oldest 12 days \(since 2026-12-10\)$' "count and oldest age"
out="$(REGISTER_FILE="$T/register.md" bash "$HERE/cycle-status.sh" --session S1 --handoff "$H" --no-net)"
chk '^merged but unproven: 2 rows' "cycle status prints the line"

# drift -> exit 1 wins over liveness
out="$(MERGED=3 bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"; rc=$?
eq "$rc" 1 "drift -> rc 1"
chk '^DRIFT: OPEN-PR/IN PR rows 2' "drift detail"

# all lanes live + no drift -> exit 0
for r in builder1 browser-verifier evidence-verifier reviewer; do bash "$HERE/heartbeat.sh" S1 "$r"; done
out="$(MERGED=0 bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"; rc=$?
eq "$rc" 0 "clean -> rc 0"; chk 'liveness: liveness: ok|liveness: ok' "liveness ok"

# a register check that did not finish cleanly is "not known", never "drift: none" (all lanes are live here, so rc 1 is the register's)
unk() { # name counter-file
  out="$(REGISTER_COUNT_BIN="$2" bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"; rc=$?
  eq "$rc" 1 "$1 -> rc 1"; chk '^drift: not known' "$1"
  n=$((n + 1)); if grep -q 'drift: none' <<< "$out"; then echo "FAIL $1 says drift: none"; fail=$((fail + 1)); fi
}
unk "the counter does not exist" "$T/missing.py"
printf 'print("TOTAL 10")\nraise RuntimeError("register unreadable")\n' > "$T/crash.py"; unk "the counter crashes after some output" "$T/crash.py"
printf 'pass\n' > "$T/silent.py"; unk "the counter says nothing and exits 0" "$T/silent.py"
printf 'print("TOTAL 10")\nprint("STORE + shared, still open: 4")\n' > "$T/offline.py"; unk "the PR check did not run" "$T/offline.py"
printf 'print("TOTAL 10")\nprint("STORE + shared, still open: 4")\nprint("gh: no network")\nprint("REGISTER PR DRIFT: fix the rows above")\nraise SystemExit(3)\n' > "$T/truthfail.py"
unk "the PR check itself failed" "$T/truthfail.py"
{ cat "$T/regcount.py"; echo 'raise SystemExit(9)'; } > "$T/badexit.py"; unk "clean text but a failing exit code" "$T/badexit.py"
chk '^register open \(store\+shared\): 4' "the failing exit code case did print its counts"

# "waiting on Ahmad" may not turn an unreadable list into 0
mv "$T/prs.json" "$T/prs.off"; out="$(bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"
chk 'waiting on Ahmad: at least 1 \(needs-ahmad PRs not known' "an unreadable PR list is not zero PRs"
mv "$T/prs.off" "$T/prs.json"

# --telegram sends the same block, flags drift in the title
rm -f "$T/notified.txt"; out="$(MERGED=2 bash "$HERE/cycle-status.sh" --session S1 --handoff "$H" --telegram)"; rc=$?
n=$((n + 1)); grep -q 'register open' "$T/notified.txt" 2>/dev/null || { echo "FAIL telegram body"; fail=$((fail + 1)); }
n=$((n + 1)); grep -q 'DRIFT' "$T/notified.args" 2>/dev/null || { echo "FAIL telegram drift title"; fail=$((fail + 1)); }
# --no-net makes no gh calls and still works
out="$(bash "$HERE/cycle-status.sh" --session S1 --handoff "$H" --no-net)"; rc=$?
eq "$rc" 0 "no-net rc (a skipped probe is not a failed one)"; chk 'register: skipped' "no-net text"

# anything that could not be read makes the run incomplete (exit 1), never clean
incomplete() { # name, then the command's environment
  local name="$1"; shift
  out="$(env "$@" MERGED=0 bash "$HERE/cycle-status.sh" --session S1 --handoff "$H")"; rc=$?
  eq "$rc" 1 "$name -> rc 1"; chk 'not known' "$name says not known"
}
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/broken"; chmod +x "$T/broken"
incomplete "GitHub cannot be read" GH_BIN="$T/broken"
# only the PR list fails: the queue reads fine, so the run would look healthy without the incomplete exit
printf '#!/usr/bin/env bash\n[ "$1" = api ] && { echo 2; exit 0; }\nexit 1\n' > "$T/no-pr-list"; chmod +x "$T/no-pr-list"
incomplete "only the PR list cannot be read" GH_BIN="$T/no-pr-list"
incomplete "the dead-run read fails" DEAD_RUNS_BIN="$T/broken"
incomplete "the stuck-PR read fails" PR_STUCK_BIN="$T/broken"
incomplete "the register file cannot be read" REGISTER_FILE=/dev/null
out="$(REGISTER_FILE="$T/missing.md" bash "$HERE/cycle-status.sh" --session S1 --handoff "$H" --no-net)"; rc=$?
eq "$rc" 1 "no register file, offline -> rc 1"; chk '^merged but unproven: not known' "no register file is not 0 rows"

if [ "$fail" -eq 0 ]; then echo "cycle-status.test: PASS ($n checks)"; else echo "cycle-status.test: FAIL ($fail of $n)"; exit 1; fi
