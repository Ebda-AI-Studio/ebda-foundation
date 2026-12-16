#!/usr/bin/env bash
# fallback.sh (Ruling OS-FALLBACK-1): the Telegram command grammar, the on/off/status state machine, the per-repo canon gate, lease hand-over,
# the literal-pid stop, and the hands arm preconditions. drain.sh, the brain and Telegram are stubs; nothing real is started or merged.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; OPS="$(pwd)"
T="$(mktemp -d)"
DECOY=""
cleanup() { touch "$T/home/.stopme" 2>/dev/null; [ -n "$DECOY" ] && kill "$DECOY" 2>/dev/null; sleep 1; rm -rf "$T"; }
trap cleanup EXIT
_pass=0; _fail=0
pass() { echo "PASS: $1"; _pass=$((_pass+1)); }
fail() { echo "FAIL: $1"; _fail=$((_fail+1)); }
alive() { ps -p "$1" >/dev/null 2>&1; }
# Evidence for a failure that only shows on a loaded Linux runner (main red 2026-12-14: on state / pid not live / status / duplicate): what `on` said, what
# the drain stub logged, every process that looks like a drain with its state and parents, the recorded pids. Every line starts with `Error:` so the OS
# suites summary (which keeps only FAIL/Error lines) prints it.
diag() {
  { echo "--- on.out"; cat "$T/on.out" 2>/dev/null; echo "--- drain.args"; cat "$T/drain.args" 2>/dev/null
    echo "--- fallback state"; ls -la "$T/state/fallback" "$T/state/drain" 2>&1; for f in "$T"/state/fallback/*.pid; do echo "$f: $(cat "$f" 2>/dev/null)"; done
    echo "--- fallback logs"; tail -5 "$T"/state/fallback/*.log 2>&1
    echo "--- processes"; ps -eo pid,ppid,pgid,sid,stat,etimes,command 2>/dev/null | grep -E 'drain|perl|sleep 300|PID' | grep -v grep; } 2>&1 | sed 's/^/Error: diag /'
}
mkdir -p "$T/home/.claude/handoff" "$T/state" "$T/proj/biz/store/scripts/ci" "$T/proj/biz/wa" "$T/proj/biz/fdn/ops" "$T/bin"
echo '#!/bin/sh' > "$T/proj/biz/store/scripts/ci/merge-gate.sh"; echo '#!/bin/sh' > "$T/proj/biz/fdn/ops/merge-gate.sh"   # wa has NO gate file on purpose
cat > "$T/repos.json" <<EOF
{"repos":[
 {"name":"t-store","repo":"o/store","dir":"biz/store","gate":"scripts/ci/merge-gate.sh"},
 {"name":"t-wa","repo":"o/wa","dir":"biz/wa","gate":"scripts/foundation/merge-gate.sh"},
 {"name":"t-fdn","repo":"o/fdn","dir":"biz/fdn","gate":"ops/merge-gate.sh","requiredJson":["A check","B check"]}]}
EOF
# stub drain: records its args and env, then idles as a loop (its command line contains drain.sh and --name <n>)
cat > "$T/bin/drain.sh" <<EOF
#!/usr/bin/env bash
case " \$* " in *" --report "*|*" --report-full "*) echo "\$*" >> "$T/report.args"; a="\$*"; n="\${a#*--name }"; n="\${n%% *}"; echo "\$n: 3 open PRs. 1 ready to merge: #5; 2 waits for a review: #6, #7."; exit 0 ;; esac
printf '%s\n' "\$*" >> "$T/drain.args"; printf '%s\n' "\${DRAIN_REQUIRED_JSON:-}" >> "$T/drain.req"
for i in \$(seq 1 200); do sleep 1; [ -f "$T/home/.stopme" ] && exit 0; done
EOF
cat > "$T/bin/leases" <<EOF
#!/usr/bin/env bash
cat "$T/leases.json"
EOF
cat > "$T/bin/lease" <<EOF
#!/usr/bin/env bash
echo "\$OS_CONTROLLER_ID \$*" >> "$T/lease.calls"
[ -f "$T/lease.sticky" ] || echo '{"leases":[]}' > "$T/leases.json"
exit 0
EOF
cat > "$T/bin/inbox" <<EOF
#!/usr/bin/env bash
case "\$1" in list) cat "$T/inbox.json" ;; ack) shift; echo "\$*" >> "$T/acks" ;; esac
EOF
cat > "$T/bin/send" <<EOF
#!/usr/bin/env bash
printf '%s\n---\n' "\$2" >> "$T/sent"
EOF
cat > "$T/bin/lastmerge" <<EOF
#!/usr/bin/env bash
echo "#7 2026-12-01T00:00:00Z"
EOF
# stub for the brain's POST /hands/halt: records the requested halt (true = hold, false = release), answers per $T/halt.mode (ok | still | refuse | down)
cat > "$T/bin/halt" <<EOF
#!/usr/bin/env bash
echo "\$1" >> "$T/halt.calls"
case "\$(cat "$T/halt.mode" 2>/dev/null || echo ok)" in
  ok) if [ "\$1" = true ]; then echo '{"ok":true,"halted":"HANDS_HALT is set on the Worker"}'; else echo "{\"ok\":true,\"halted\":null,\"until\":\$(( \$(date +%s) * 1000 + 21600000 ))}"; fi ;;
  still) echo '{"ok":true,"halted":"halted: cost stop"}' ;;
  refuse) echo '{"error":"unauthorized"}' ;;
  down) exit 7 ;;
esac
EOF
chmod +x "$T"/bin/*
echo '{"leases":[]}' > "$T/leases.json"
# stub hands runner: --check answers from a file, a plain start is recorded and stays alive; launchctl says "not loaded" unless told otherwise
mkdir -p "$T/hands/providers"
cat > "$T/hands/providers/mac-local.sh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = --check ]; then cat "$T/hands.check" 2>/dev/null; [ ! -f "$T/hands.check" ]; exit \$?; fi
echo run >> "$T/hands.runs"; for i in \$(seq 1 60); do sleep 1; [ -f "$T/home/.stopme" ] && exit 0; done
EOF
echo '// --status' > "$T/hands/run-batch.mjs"
printf '#!/bin/sh\necho "total spend: 4.20 USD"\n' > "$T/bin/node"; printf '#!/bin/sh\n[ -f "%s/hands.loaded" ]\n' "$T" > "$T/bin/launchctl"; chmod +x "$T/bin/node" "$T/bin/launchctl"
FB() { env FALLBACK_HANDS_DIR="$T/hands" HOME="$T/home" PATH="$T/bin:$PATH" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/svc.env" OS_STATE_DIR="$T/state" OS_LOCK_DIR="$T/state/locks" OS_PROJECTS_DIR="$T/proj" \
  FALLBACK_REPOS_FILE="$T/repos.json" FALLBACK_DRAIN="$T/bin/drain.sh" FALLBACK_LEASES_CMD="$T/bin/leases" FALLBACK_LEASE_CMD="$T/bin/lease" FALLBACK_INBOX_CMD="$T/bin/inbox" \
  FALLBACK_SEND_CMD="$T/bin/send" FALLBACK_LAST_MERGE_CMD="$T/bin/lastmerge" FALLBACK_HALT_CMD="$T/bin/halt" FALLBACK_GLOBAL_STOP="$T/home/.claude/handoff/drain.stop" FALLBACK_NO_GRACE=1 "$@"; }

# --- 1. on: store + fdn start with their OWN canon gate and --hold-risky; wa is refused (gate missing), never the default gate
FB bash "$OPS/fallback.sh" on > "$T/on.out" 2>&1; rc=$?
sleep 1
{ grep -q -- "--gate $T/proj/biz/store/scripts/ci/merge-gate.sh" "$T/drain.args" && grep -q -- "--hold-risky" "$T/drain.args" && grep -q -- "--gate $T/proj/biz/fdn/ops/merge-gate.sh" "$T/drain.args"; } && pass "drain started with each repo's own gate path and --hold-risky" || { fail "gate args"; cat "$T/drain.args" "$T/on.out"; }
{ [ "$(wc -l < "$T/drain.args" | tr -d ' ')" = 2 ] && grep -q 't-wa: refused, its gate' "$T/on.out"; } && pass "a repo whose gate file is missing is refused (no drain, no default gate)" || { fail "wa refusal"; cat "$T/on.out"; }
grep -q '"A check", "B check"' "$T/drain.req" && pass "the foundation's required-checks JSON reaches drain as DRAIN_REQUIRED_JSON" || { fail "required json"; cat "$T/drain.req"; }
grep -q -- '--freeze' "$T/drain.args" && fail "freeze present" || pass "no --freeze (fallback only merges)"
{ [ -f "$T/state/drain/t-store.enabled" ] && [ ! -f "$T/state/drain/t-store.stop" ] && [ "$(cat "$T/state/fallback/mode")" = on ]; } && pass "on: enabled file touched, stop file absent, mode=on" || { fail "on state"; diag; }
P1="$(cat "$T/state/fallback/t-store.pid")"; alive "$P1" && pass "recorded pid is live" || { fail "pid not live"; diag; }
[ "$rc" = 0 ] && pass "on exits 0 when at least one loop runs" || fail "on rc=$rc"

[ "$(grep -c -- '--reviewed-only' "$T/drain.args")" = 2 ] && [ -f "$T/state/drain/t-store.reviewed-only" ] && pass "every loop gets --reviewed-only, and the marker makes any other drain of the repo obey it" || { fail "reviewed-only"; cat "$T/drain.args"; }
grep -q 't-store: 3 open PRs. 1 ready to merge: #5; 2 waits for a review: #6, #7' "$T/on.out" && pass "the reply to 'on' says how many PRs are ready and which wait for a review" || { fail "on words"; cat "$T/on.out"; }

# --- 2. status
FB bash "$OPS/fallback.sh" status > "$T/st.out" 2>&1
{ grep -q 'fallback: on' "$T/st.out" && grep -q "t-store: running (pid $P1, ours)" "$T/st.out" && grep -q 'last merge: #7' "$T/st.out" && grep -q 'lease: free' "$T/st.out" && grep -q 't-wa: not running' "$T/st.out" && grep -q 'hands: not armed' "$T/st.out"; } && pass "status reports loops, lease, last merge, hands mode" || { fail "status"; cat "$T/st.out"; diag; }

grep -q 'waits for a review: #6, #7' "$T/st.out" && pass "status names the PRs that wait for a review" || { fail "status words"; cat "$T/st.out"; }
printf 'ready\t11\t\nreview\t12\tx\nmain\tred\n' > "$T/state/drain/t-store.report"; : > "$T/report.args"
FB bash "$OPS/fallback.sh" status > "$T/st1.out" 2>&1
{ grep -q 't-store: 2 open PRs. 1 ready to merge: #11; 1 waits for a review: #12' "$T/st1.out" && grep -q 'main is RED' "$T/st1.out" && grep -q 'checked 0 min ago' "$T/st1.out" && ! grep -q -- '--name t-store ' "$T/report.args"; } && pass "status uses the running loop's own fresh report" || { fail "loop report"; cat "$T/st1.out"; }

# --- 3. second on does not start a duplicate
FB bash "$OPS/fallback.sh" on > "$T/on2.out" 2>&1; sleep 1
{ [ "$(wc -l < "$T/drain.args" | tr -d ' ')" = 2 ] && grep -q 'already running' "$T/on2.out"; } && pass "on twice does not start a second loop" || { fail "duplicate"; cat "$T/on2.out"; diag; }

# --- 4. off: stop file written, enabled removed, ONLY the recorded drain pid is signalled; an unrelated process with a recorded pid is not
sleep 300 & DECOY=$!
echo "$DECOY" > "$T/state/fallback/t-wa.pid"
FB bash "$OPS/fallback.sh" off > "$T/off.out" 2>&1; sleep 1
{ ! alive "$P1" && [ -f "$T/state/drain/t-store.stop" ] && [ ! -f "$T/state/drain/t-store.enabled" ] && [ "$(cat "$T/state/fallback/mode")" = off ]; } && pass "off: pid gone, stop file present, enabled removed" || { fail "off state"; cat "$T/off.out"; }
alive "$DECOY" && pass "off never signals a pid that is not a drain.sh for that repo (decoy survived)" || fail "decoy killed"
FB bash "$OPS/fallback.sh" status > "$T/st2.out" 2>&1
grep -q 'stop=yes' "$T/st2.out" && pass "status after off shows the stop file" || fail "status after off"

# --- 4b. dry run: prints, changes nothing
rm -rf "$T/state2"; : > "$T/drain.args"; : > "$T/lease.calls"; : > "$T/report.args"; touch "$T/home/.claude/handoff/drain.stop"
for c in "on --dry-run" "on --dry-run --force" "status --would-merge"; do
  # shellcheck disable=SC2086
  FB env OS_STATE_DIR="$T/state2" bash "$OPS/fallback.sh" $c > "$T/dry.out" 2>&1
  { grep -q 'DRY RUN' "$T/dry.out" && grep -q '1 ready to merge: #5' "$T/dry.out" && [ ! -s "$T/drain.args" ] && [ ! -s "$T/lease.calls" ] && [ -f "$T/home/.claude/handoff/drain.stop" ] && [ -z "$(find "$T/state2" -type f)" ]; } && pass "'$c' starts nothing, releases no lease, leaves the stop file and writes no state" || { fail "dry run $c"; cat "$T/dry.out"; find "$T/state2" -type f; }
done
rm -f "$T/home/.claude/handoff/drain.stop"

# --- 4c. a loop that died (restart of the Mac, crash) is started again by the poll; never after off, against a lease or without end
echo '{"items":[]}' > "$T/inbox.json"; rm -f "$T/state/drain/"*.stop "$T/state/fallback/t-wa.pid"
FB bash "$OPS/fallback.sh" on >/dev/null 2>&1; K="$(cat "$T/state/fallback/t-store.pid")"; kill "$K"; sleep 1; : > "$T/drain.args"; : > "$T/sent"
FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; N="$(cat "$T/state/fallback/t-store.pid")"; sleep 1
{ [ "$N" != "$K" ] && alive "$N" && [ "$(grep -c -- '--reviewed-only' "$T/drain.args")" = 1 ] && grep -q 't-store loop had stopped' "$T/sent"; } && pass "poll starts a dead loop again (reviewed PRs only) and says so; the live one is left alone" || { fail "revive"; cat "$T/drain.args" "$T/sent"; }
kill "$N"; sleep 1; : > "$T/drain.args"; echo '{"leases":[{"repo":"o/store","holder":"ctl-30","claimedAt":1}]}' > "$T/leases.json"
FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; [ ! -s "$T/drain.args" ] && pass "a dead loop is not started against a controller lease" || fail "revive against a lease"
echo '{"leases":[]}' > "$T/leases.json"; for i in 1 2 3 4 5; do date +%s; done > "$T/state/fallback/t-store.restarts"; : > "$T/sent"
FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1
{ [ ! -s "$T/drain.args" ] && [ "$(grep -c 'stopped 5 times in an hour' "$T/sent")" = 1 ]; } && pass "after 5 restarts in an hour it waits and says so once" || { fail "revive cap"; cat "$T/sent"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1
{ [ ! -s "$T/drain.args" ] && [ ! -f "$T/state/drain/t-store.reviewed-only" ]; } && pass "after off the poll starts nothing" || fail "revive after off"

# --- 5. lease: a STALE holder (renewed > 20 min ago) is released as that holder, named in the reply, then started; a FRESH one is refused unless --force
OLD=$(( $(date +%s) * 1000 - 60 * 60000 )); FRESH=$(( $(date +%s) * 1000 - 3 * 60000 ))
rm -f "$T/state/drain/"*.stop; : > "$T/drain.args"
echo "{\"leases\":[{\"repo\":\"O/Store\",\"holder\":\"ctl-14\",\"claimedAt\":$OLD}]}" > "$T/leases.json"
FB bash "$OPS/fallback.sh" on > "$T/on3.out" 2>&1; sleep 1
{ grep -q 'ctl-14 release o/store' "$T/lease.calls" && grep -q 't-store: drain started' "$T/on3.out" && grep -q 'controller lease released (holder ctl-14): stop that session' "$T/on3.out"; } && pass "stale lease released as its holder, the reply names the holder and says stop that session" || { fail "lease handover"; cat "$T/on3.out" "$T/lease.calls"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
rm -f "$T/state/drain/"*.stop; : > "$T/drain.args"; : > "$T/lease.calls"
echo "{\"leases\":[{\"repo\":\"o/store\",\"holder\":\"ctl-14\",\"claimedAt\":$FRESH}]}" > "$T/leases.json"
FB bash "$OPS/fallback.sh" on > "$T/on4.out" 2>&1; sleep 1
{ grep -q 'live controller lease held by ctl-14 (renewed 3 min ago): not taken over' "$T/on4.out" && ! grep -q 'biz/store' "$T/drain.args" && [ ! -s "$T/lease.calls" ]; } && pass "a lease renewed 3 min ago is NOT taken over (no release call, no drain)" || { fail "fresh lease"; cat "$T/on4.out"; }
echo '{"leases":[{"repo":"o/store","holder":"ctl-14"}]}' > "$T/leases.json"
FB bash "$OPS/fallback.sh" on > "$T/on4b.out" 2>&1
grep -q 'renewal time unknown' "$T/on4b.out" && pass "a lease with no reported claim time counts as fresh (fail closed)" || fail "unknown claim time"
echo "{\"leases\":[{\"repo\":\"o/store\",\"holder\":\"ctl-14\",\"claimedAt\":$FRESH}]}" > "$T/leases.json"
FB bash "$OPS/fallback.sh" on --force > "$T/on4c.out" 2>&1; sleep 1
{ grep -q 'ctl-14 release' "$T/lease.calls" && grep -q 'controller lease released (holder ctl-14): stop that session' "$T/on4c.out" && grep -q 't-store: drain started' "$T/on4c.out"; } && pass "--force takes over a fresh lease and names the holder" || { fail "force"; cat "$T/on4c.out"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
rm -f "$T/state/drain/"*.stop; : > "$T/drain.args"; touch "$T/lease.sticky"
echo "{\"leases\":[{\"repo\":\"o/store\",\"holder\":\"ctl-14\",\"claimedAt\":$OLD}]}" > "$T/leases.json"
FB bash "$OPS/fallback.sh" on > "$T/on4d.out" 2>&1; sleep 1
{ grep -q 't-store: lease still held (ctl-14' "$T/on4d.out" && ! grep -q 'biz/store' "$T/drain.args"; } && pass "a lease that cannot be released blocks that repo (fail closed)" || { fail "sticky lease"; cat "$T/on4d.out"; }
echo 'not json' > "$T/leases.json"
FB bash "$OPS/fallback.sh" on > "$T/on5.out" 2>&1
{ grep -q 'lease state unreadable' "$T/on5.out" && grep -q "send '/fallback on --force'" "$T/on5.out" && ! grep -q 'drain started' "$T/on5.out"; } && pass "an unreadable lease list refuses (unknown is not free) and says how to go on" || { fail "unknown lease"; cat "$T/on5.out"; }
FB bash "$OPS/fallback.sh" on --force > "$T/on5f.out" 2>&1; sleep 1
{ grep -q 't-store: drain started' "$T/on5f.out" && grep -q 'o/store: lease state unreadable (brain/token); taken over because you sent --force' "$T/on5f.out"; } && pass "--force with an unreadable lease list takes the repo over and says so" || { fail "force on unreadable lease"; cat "$T/on5f.out"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; rm -f "$T/lease.sticky"; echo '{"leases":[]}' > "$T/leases.json"

# --- 6. a global stop file would make every drain idle silently: refused loudly; --force parks it (renamed, never deleted)
touch "$T/home/.claude/handoff/drain.stop"; : > "$T/drain.args"
FB bash "$OPS/fallback.sh" on > "$T/on6.out" 2>&1; rc6=$?; sleep 1
{ [ "$rc6" != 0 ] && grep -q 'refused, 0 started' "$T/on6.out" && grep -q 'send /fallback on --force' "$T/on6.out" && [ -f "$T/home/.claude/handoff/drain.stop" ] && [ ! -s "$T/drain.args" ]; } && pass "a global drain.stop makes 'on' refuse loudly (nothing started, file left, says how to go on)" || { fail "global stop refusal"; cat "$T/on6.out"; }
FB bash "$OPS/fallback.sh" on --force > "$T/on6f.out" 2>&1; sleep 1
{ [ ! -f "$T/home/.claude/handoff/drain.stop" ] && compgen -G "$T/home/.claude/handoff/drain.stop.parked-*" >/dev/null && grep -q 'global stop file parked as' "$T/on6f.out" && grep -q 't-store: drain started' "$T/on6f.out"; } && pass "--force parks the global drain.stop (renamed, not deleted) and starts" || { fail "global stop force"; cat "$T/on6f.out"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; rm -f "$T/home/.claude/handoff/"drain.stop*

# --- 6b. the loop must be ALIVE after `on`, and must outlive the process that started it (2026-12-01 rehearsal 3: all three loops died within a second
# because they were children of the launchd-run poll job; launchd kills a job's leftover process group when the job exits)
cat > "$T/bin/dying-drain.sh" <<EOF
#!/usr/bin/env bash
echo "boom: lib/args.sh not found" >&2
exit 2
EOF
chmod +x "$T/bin/dying-drain.sh"; : > "$T/drain.args"
FB env FALLBACK_DRAIN="$T/bin/dying-drain.sh" FALLBACK_ALIVE_WAIT=1 bash "$OPS/fallback.sh" on > "$T/on6b.out" 2>&1; rc6b=$?
{ [ "$rc6b" != 0 ] && grep -q 't-store: NOT RUNNING: the drain loop (pid [0-9]*) was gone 1s after it started' "$T/on6b.out" && grep -q 'boom: lib/args.sh not found' "$T/on6b.out" && ! grep -q 'drain started' "$T/on6b.out" && [ "$(cat "$T/state/fallback/mode")" = off ] && [ ! -f "$T/state/fallback/t-store.pid" ] && [ ! -f "$T/state/drain/t-store.enabled" ]; } && pass "a loop that dies right after starting is reported loudly (NOT RUNNING + its last log line), not counted as started, and leaves no pid/enabled file" || { fail "dead loop reported as started"; cat "$T/on6b.out"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; rm -f "$T/state/drain/"*.stop
# launchd's behaviour, simulated: the job (this `on`) runs in its own process group; when its main process exits the whole group is killed
cat > "$T/run-on.sh" <<EOF
#!/usr/bin/env bash
exec env HOME="$T/home" PATH="$T/bin:$PATH" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/svc.env" OS_STATE_DIR="$T/state" OS_LOCK_DIR="$T/state/locks" OS_PROJECTS_DIR="$T/proj" \
  FALLBACK_REPOS_FILE="$T/repos.json" FALLBACK_DRAIN="$T/bin/drain.sh" FALLBACK_LEASES_CMD="$T/bin/leases" FALLBACK_LEASE_CMD="$T/bin/lease" FALLBACK_INBOX_CMD="$T/bin/inbox" \
  FALLBACK_SEND_CMD="$T/bin/send" FALLBACK_LAST_MERGE_CMD="$T/bin/lastmerge" FALLBACK_GLOBAL_STOP="$T/home/.claude/handoff/drain.stop" FALLBACK_NO_GRACE=1 FALLBACK_ALIVE_WAIT=1 \
  bash "$OPS/fallback.sh" on
EOF
chmod +x "$T/run-on.sh"
python3 -I -c '
import os,signal,subprocess,sys
p=subprocess.Popen(["bash",sys.argv[1]],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
p.wait()
try: os.killpg(p.pid,signal.SIGKILL)
except ProcessLookupError: pass' "$T/run-on.sh"
sleep 1
sp="$(head -1 "$T/state/fallback/t-store.pid" 2>/dev/null)"
{ [ -n "$sp" ] && alive "$sp"; } && pass "a loop started by 'on' survives the death of the process group that started it (launchd's kill)" || fail "loop did not survive its parent's process group being killed"
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; rm -f "$T/state/drain/"*.stop

# --- 7. hands arming: needs only the Keychain item; NO dollar cap and no Console limit marker is required (OS-FALLBACK-2)
: > "$T/svc.env"
FB env FALLBACK_KEYCHAIN_CHECK_CMD=false bash "$OPS/fallback.sh" on --hands > "$T/h1c.out" 2>&1
{ grep -q 'no Keychain item' "$T/h1c.out" && [ ! -f "$T/state/fallback/hands.armed" ]; } && pass "hands: no Keychain item -> not armed" || fail "hands keychain"
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > "$T/h2.out" 2>&1
{ [ -f "$T/state/fallback/hands.armed" ] && grep -q 'brain halt: lifted for the Mac' "$T/h2.out" && grep -q 'NO dollar cap' "$T/h2.out" && [ "$(tail -1 "$T/halt.calls")" = false ]; } && pass "hands: armed with the key alone (no daily budget, no limit marker), says there is no dollar cap, and asks the brain to lift its halt for the Mac" || { fail "hands arm"; cat "$T/h2.out"; }
# the runner is really started (2026-12-02: "armed" was said and nothing ever ran), once, detached, and stopped by off
echo '{"items":[]}' > "$T/inbox.json"; : > "$T/hands.runs"; touch "$T/hands.loaded"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; sleep 1
[ ! -s "$T/hands.runs" ] && pass "hands: no second runner beside the loaded launchd job" || fail "hands beside launchd"
rm -f "$T/hands.loaded"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; sleep 1; HP="$(cat "$T/state/fallback/hands.pid" 2>/dev/null)"
rm -f "$T/state/fallback/hands.last"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; sleep 1
{ [ "$(wc -l < "$T/hands.runs" | tr -d ' ')" = 1 ] && alive "$HP"; } && pass "hands: the poll starts one runner while armed, and none while it still runs" || { fail "hands runner"; cat "$T/hands.runs"; }
FB bash "$OPS/fallback.sh" status 2>&1 | grep 'total spend: 4.20' >/dev/null && pass "status shows the runner's own spend lines" || fail "hands status lines"
kill "$HP"; sleep 1; date +%s > "$T/state/fallback/hands.last"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; sleep 1
[ "$(wc -l < "$T/hands.runs" | tr -d ' ')" = 1 ] && pass "hands: not started again within 5 minutes" || fail "hands interval"
echo 1 > "$T/state/fallback/hands.last"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; sleep 1; HP="$(cat "$T/state/fallback/hands.pid")"
# status reports the spend ledger (per job and per day), never a cap
mkdir -p "$T/state/fallback/hands-spend"; printf '1.2500\n0.7500\n' > "$T/state/fallback/hands-spend/$(date -u +%Y-%m-%d).usd"
FB bash "$OPS/fallback.sh" status > "$T/hs.out" 2>&1
{ grep -q 'spend today (UTC): \$2.00 over 2 job(s), last job \$0.75' "$T/hs.out" && ! grep -q 'daily cap' "$T/hs.out"; } && pass "status reports the hands spend per day and last job, and names no daily cap" || { fail "status spend"; grep hands "$T/hs.out"; }
rm -rf "$T/state/fallback/hands-spend"
FB bash "$OPS/fallback.sh" off > "$T/h3.out" 2>&1
{ [ ! -f "$T/state/fallback/hands.armed" ] && grep -q 'hands: disarmed; brain halt: restored' "$T/h3.out" && [ "$(tail -1 "$T/halt.calls")" = true ]; } && pass "off disarms the hands and asks the brain to put its halt back" || { fail "disarm"; cat "$T/h3.out"; }
{ ! alive "$HP" && [ ! -f "$T/state/fallback/hands.pid" ]; } && pass "off stops the runner it started (its recorded pid only)" || fail "runner alive after off"
: > "$T/hands.runs"; FB bash "$OPS/fallback.sh" poll >/dev/null 2>&1; [ ! -s "$T/hands.runs" ] && pass "after off the poll starts no runner" || fail "runner after off"
printf 'ok node\nMISSING repo config\n' > "$T/hands.check"; : > "$T/halt.calls"
FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > "$T/hc.out" 2>&1
{ grep -q 'hands: NOT armed, the runner is not ready' "$T/hc.out" && grep -q 'MISSING repo config' "$T/hc.out" && [ ! -f "$T/state/fallback/hands.armed" ] && [ ! -s "$T/halt.calls" ]; } && pass "hands: something missing -> not armed, the reply names it, the brain's halt is not touched" || { fail "hands check"; cat "$T/hc.out"; }
rm -f "$T/hands.check"; FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
mkdir -p "$T/oldhands/providers"; printf '#!/bin/sh\necho run >> "%s/hands.runs"\n' "$T" > "$T/oldhands/providers/mac-local.sh"; : > "$T/hands.runs"
for hd in "$T/oldhands" "$T/nohands"; do
  FB env FALLBACK_HANDS_DIR="$hd" FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > "$T/hn.out" 2>&1
  { grep -q 'NOT armed, hands runner not found' "$T/hn.out" && [ ! -s "$T/hands.runs" ]; } && pass "hands: runner ${hd##*/}: not armed and never run (an older one would start a paid run on --check)" || { fail "hands ${hd##*/}"; cat "$T/hn.out"; }
  FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
done
# the brain's halt lift must be loud when it does not happen (gap #7: a reply that said "armed" while the brain still handed out nothing)
for mode in refuse down still; do
  echo "$mode" > "$T/halt.mode"
  FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > "$T/h6-$mode.out" 2>&1
  { grep -q 'brain halt: NOT lifted' "$T/h6-$mode.out" && grep -q 'the hands cannot run' "$T/h6-$mode.out"; } && pass "hands: brain answer '$mode' -> reply says the halt was NOT lifted and the hands cannot run" || { fail "halt not lifted ($mode) not loud"; cat "$T/h6-$mode.out"; }
  FB bash "$OPS/fallback.sh" off > "$T/h7-$mode.out" 2>&1
done
echo down > "$T/halt.mode"; FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands >/dev/null 2>&1
FB bash "$OPS/fallback.sh" off > "$T/h8.out" 2>&1
{ grep -q 'brain halt: NOT restored' "$T/h8.out" && grep -q 'lapses by itself' "$T/h8.out"; } && pass "off: a brain that does not answer is reported (NOT restored, says it lapses by itself)" || { fail "off with brain down"; cat "$T/h8.out"; }
echo ok > "$T/halt.mode"; : > "$T/halt.calls"
FB bash "$OPS/fallback.sh" on > /dev/null 2>&1; FB bash "$OPS/fallback.sh" off > /dev/null 2>&1
[ ! -s "$T/halt.calls" ] && pass "without --hands the brain's halt is never touched (no call on 'on' or 'off')" || fail "halt touched without --hands"
# keepalive: while mode=on and the hands are armed, EVERY poll cycle renews the brain's release (it lapses only if this Mac or its poll dies); off never renews
echo '{"items":[]}' > "$T/inbox.json"; : > "$T/halt.calls"; : > "$T/sent"; rm -f "$T/state/fallback/hands.keepalive-error"
FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > /dev/null 2>&1
U1="$(cat "$T/state/fallback/hands.release-until")"; sleep 1
FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1; U2="$(cat "$T/state/fallback/hands.release-until")"; sleep 1
FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1; U3="$(cat "$T/state/fallback/hands.release-until")"
{ [ "$U2" -gt "$U1" ] && [ "$U3" -gt "$U2" ] && [ "$(grep -c false "$T/halt.calls")" = 3 ]; } && pass "keepalive: each poll cycle while on --hands renews the release (expiry moved forward twice, one renewal per cycle)" || { fail "keepalive renewals"; echo "$U1 $U2 $U3"; cat "$T/halt.calls"; }
FB bash "$OPS/fallback.sh" status > "$T/ks.out" 2>&1
grep -q 'brain release expires 20[0-9-]* [0-9:]* UTC (in [0-9]* min) (renewed every poll cycle)' "$T/ks.out" && pass "status shows the release expiry" || { fail "status expiry"; grep hands "$T/ks.out"; }
FB bash "$OPS/fallback.sh" off > /dev/null 2>&1; n0="$(wc -l < "$T/halt.calls" | tr -d ' ')"
FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1; FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1
{ [ "$(wc -l < "$T/halt.calls" | tr -d ' ')" = "$n0" ] && [ "$(tail -1 "$T/halt.calls")" = true ] && [ ! -f "$T/state/fallback/hands.release-until" ]; } && pass "mode off: the brain halt is restored at once and no poll renews it afterwards" || { fail "renewal after off"; cat "$T/halt.calls"; }
# a failing renewal is said ONCE and cleared by the next success
FB env FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" on --hands > /dev/null 2>&1; : > "$T/sent"; echo down > "$T/halt.mode"
FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1; FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1
{ [ "$(grep -c 'hands keepalive FAILED' "$T/sent")" = 1 ] && grep -q 'lapses at' "$T/sent" && [ -f "$T/state/fallback/hands.keepalive-error" ]; } && pass "a failing renewal is reported once (with when the halt returns), not every minute" || { fail "keepalive failure report"; cat "$T/sent"; }
echo ok > "$T/halt.mode"; FB bash "$OPS/fallback.sh" poll > /dev/null 2>&1
[ ! -f "$T/state/fallback/hands.keepalive-error" ] && pass "the next successful renewal clears the failure" || fail "keepalive error not cleared"
FB bash "$OPS/fallback.sh" off > /dev/null 2>&1
# lease read: the Mac bearer comes from the Keychain (service ebda-os-brain-HANDS_MAC_TOKEN) when the services env has none; curl and security are stubs
# (security records ONLY its arguments and returns a fake token; curl records the header it was handed on stdin, never to a log of real values)
cat > "$T/bin/security" <<EOF2
#!/bin/sh
printf '%s\n' "\$*" >> "$T/security2.args"
echo fake-bearer-for-test
EOF2
cat > "$T/bin/curl" <<EOF2
#!/bin/sh
cat > "$T/curl.stdin"; printf '%s\n' "\$*" > "$T/curl.args"; echo '{"leases":[]}'
EOF2
chmod +x "$T/bin/security" "$T/bin/curl"; : > "$T/security2.args"; printf 'BRAIN_URL=https://brain.test\n' > "$T/svc.env"
env HOME="$T/home" PATH="$T/bin:$PATH" EBDA_OS_LOCAL_ENV="$T/none.env" OS_SERVICES_ENV="$T/svc.env" OS_STATE_DIR="$T/state" OS_LOCK_DIR="$T/state/locks" OS_PROJECTS_DIR="$T/proj" \
  FALLBACK_REPOS_FILE="$T/repos.json" FALLBACK_DRAIN="$T/bin/drain.sh" FALLBACK_LAST_MERGE_CMD="$T/bin/lastmerge" FALLBACK_GLOBAL_STOP="$T/home/.claude/handoff/drain.stop" bash "$OPS/fallback.sh" status > "$T/ls.out" 2>&1
{ grep -qx 'find-generic-password -s ebda-os-brain-HANDS_MAC_TOKEN -w' "$T/security2.args" && grep -q 'Bearer fake-bearer-for-test' "$T/curl.stdin" && grep -q 'brain.test/hands/leases' "$T/curl.args" && ! grep -q 'fake-bearer-for-test' "$T/ls.out" && grep -q 'lease: free' "$T/ls.out"; } && pass "status reads the lease with the Keychain bearer (right service, sent on stdin, never printed)" || { fail "keychain bearer for leases"; cat "$T/security2.args" "$T/curl.args" 2>/dev/null; }
rm -f "$T/bin/security" "$T/bin/curl"
# hands Keychain service name: HANDS_API_KEYCHAIN_SERVICE (per-machine local env) is honoured like mac-local.sh does; default otherwise.
# `security` is a stub that records ONLY its arguments (the service name); no value is read, and the real Keychain is never touched.
cat > "$T/bin/security" <<EOF2
#!/bin/sh
printf '%s\n' "\$*" >> "$T/security.args"
exit 0
EOF2
chmod +x "$T/bin/security"; : > "$T/security.args"
printf 'HANDS_API_KEYCHAIN_SERVICE=ebda-hands-anthropic-key\n' > "$T/override.env"
FB env EBDA_OS_LOCAL_ENV="$T/override.env" bash "$OPS/fallback.sh" on --hands > "$T/h4.out" 2>&1
{ grep -qx 'find-generic-password -s ebda-hands-anthropic-key' "$T/security.args" && [ -f "$T/state/fallback/hands.armed" ]; } && pass "hands: HANDS_API_KEYCHAIN_SERVICE override is the service looked up" || { fail "hands keychain override"; cat "$T/security.args"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1; : > "$T/security.args"
FB bash "$OPS/fallback.sh" on --hands > "$T/h5.out" 2>&1
{ grep -qx 'find-generic-password -s ebda-anthropic-api-key' "$T/security.args"; } && pass "hands: default service is ebda-anthropic-api-key" || { fail "hands keychain default"; cat "$T/security.args"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
grep -q -- ' -w' "$T/security.args" && fail "the key value was requested (-w)" || pass "hands: the Keychain lookup never asks for the value"
rm -f "$T/bin/security"

# --- 8. poll: Telegram command grammar, freshness, attachments; other texts untouched
NOW=1800000000000
python3 -I -c '
import json,sys
now=int(sys.argv[1])
rows=[("i1","/fallback on",1,False),("i2","/fallback on; rm -rf ~",1,False),("i3","hello controller",1,False),("i4","/fallback status",1,False),("i5","/fallback off",60,False),("i6","/fallback on --hands off",1,False),("i7","/fallback status",1,True),("i8","/fallback off --hands",1,False),("i9","/fallback on --force --force",1,False)]
print(json.dumps({"items":[{"id":i,"text":t,"at":now-m*60000,**({"file":{"kind":"photo"}} if f else {})} for i,t,m,f in rows]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"; : > "$T/acks"; : > "$T/drain.args"
FB env FALLBACK_NOW_MS=$NOW bash "$OPS/fallback.sh" poll > "$T/poll.out" 2>&1; sleep 1
[ "$(grep -c -- '--name' "$T/drain.args")" = 2 ] && pass "poll: '/fallback on' acted on (loops started)" || { fail "poll on"; cat "$T/poll.out" "$T/drain.args"; }
{ grep -q 'i2' "$T/acks" && grep -q 'i6' "$T/acks" && grep -q 'i8' "$T/acks" && [ "$(grep -c 'not a valid command' "$T/sent")" = 5 ] && grep -q 'i9' "$T/acks"; } && pass "poll: injected / malformed / attachment commands are ignored and answered, not executed (incl. 'on; rm -rf')" || { fail "poll invalid"; cat "$T/sent" "$T/acks"; }
grep -q 'i3' "$T/acks" && fail "i3 acked" || pass "poll: a text that is not a /fallback command is left unread for the controller"
{ grep -q "fallback off:" "$T/sent" && ! grep -q "'off' is 60 min old" "$T/sent" && [ "$(cat "$T/state/fallback/off-at")" = "$((NOW - 3600000))" ]; } && pass "poll: a '/fallback off' 60 minutes old is obeyed (only 'on' has a freshness limit)" || { fail "old off"; cat "$T/sent"; }
{ [ -f "$T/state/drain/t-store.enabled" ] && [ "$(grep -c -- '--name' "$T/drain.args")" = 2 ]; } && pass "poll: the fresh 'on' sent AFTER that old off still starts the loops" || fail "fresh on after an old off ignored"
grep -q 'fallback: on' "$T/sent" && pass "poll: status reply sent" || fail "status reply"
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1

# --- 8b. a mistyped command switches nothing on; an `on` sent before a later `off` never runs (also when its ack failed); a restart never undoes an off
rm -f "$T/state/fallback/off-at" "$T/state/drain/"*.stop; echo '{"items":[]}' > "$T/inbox.json"; : > "$T/drain.args"
for typo in "--dryrun" "foo" "--hands --dry_run"; do
  # shellcheck disable=SC2086
  FB bash "$OPS/fallback.sh" on $typo > "$T/typo.out" 2>&1; rc=$?
  { [ "$rc" != 0 ] && grep -q 'NOTHING was switched on' "$T/typo.out" && [ ! -s "$T/drain.args" ] && [ "$(cat "$T/state/fallback/mode")" != on ] && [ ! -f "$T/state/drain/t-store.enabled" ]; } && pass "terminal: 'on $typo' switches nothing on and says so" || { fail "typo '$typo'"; cat "$T/typo.out"; }
done
python3 -I -c '
import json,sys
now=int(sys.argv[1])
print(json.dumps({"items":[{"id":"o1","text":"/fallback on","at":now-5*60000},{"id":"o2","text":"/fallback off","at":now-60000}]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"; : > "$T/acks"; : > "$T/drain.args"
FB env FALLBACK_NOW_MS=$NOW bash "$OPS/fallback.sh" poll > /dev/null 2>&1; sleep 1
{ [ ! -s "$T/drain.args" ] && grep -q 'was sent before a later off' "$T/sent" && grep -q 'o1' "$T/acks" && grep -q 'o2' "$T/acks"; } && pass "poll: an 'on' older than a later 'off' in the same read is not run" || { fail "on before off"; cat "$T/sent" "$T/drain.args"; }
python3 -I -c '
import json,sys
now=int(sys.argv[1])
print(json.dumps({"items":[{"id":"o1","text":"/fallback on","at":now-5*60000}]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"; FB env FALLBACK_NOW_MS=$NOW bash "$OPS/fallback.sh" poll > /dev/null 2>&1; sleep 1
{ [ ! -s "$T/drain.args" ] && grep -q 'before a later off' "$T/sent"; } && pass "poll: that 'on', read again alone (its ack had failed), is still not run" || { fail "on replay"; cat "$T/sent" "$T/drain.args"; }
python3 -I -c '
import json,sys
now=int(sys.argv[1])
print(json.dumps({"items":[{"id":"o2","text":"/fallback off","at":now-60000}]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"; FB env FALLBACK_NOW_MS=$NOW bash "$OPS/fallback.sh" poll > /dev/null 2>&1
grep -q 'already carried out' "$T/sent" && pass "poll: an 'off' read again does nothing new" || { fail "off replay"; cat "$T/sent"; }
python3 -I -c '
import json,sys
now=int(sys.argv[1])
print(json.dumps({"items":[{"id":"o3","text":"/fallback on","at":now-20000}]}))' "$NOW" > "$T/inbox.json"
FB env FALLBACK_NOW_MS=$NOW bash "$OPS/fallback.sh" poll > /dev/null 2>&1; sleep 1
[ "$(grep -c -- '--name' "$T/drain.args")" = 2 ] && pass "poll: an 'on' sent after the 'off' starts the loops" || { fail "on after off"; cat "$T/drain.args"; }
# a dead loop is started again by the poll only while nobody switched it off: the stop file or the removed switch that appears DURING the lease read wins
echo '{"items":[]}' > "$T/inbox.json"; rm -f "$T/state/drain/"*.stop; : > "$T/sent"
K="$(cat "$T/state/fallback/t-store.pid")"; kill "$K"; sleep 1; : > "$T/drain.args"
printf '#!/usr/bin/env bash\ntouch "%s/state/drain/t-store.stop"\ncat "%s/leases.json"\n' "$T" "$T" > "$T/bin/leases-stop"; chmod +x "$T/bin/leases-stop"
FB env FALLBACK_LEASES_CMD="$T/bin/leases-stop" bash "$OPS/fallback.sh" poll > /dev/null 2>&1; sleep 1
{ [ ! -s "$T/drain.args" ] && [ -f "$T/state/drain/t-store.stop" ]; } && pass "restart: an off (stop file) that comes during the lease read is not undone" || { fail "restart undid the stop file"; cat "$T/drain.args"; }
rm -f "$T/state/drain/t-store.stop"
printf '#!/usr/bin/env bash\nrm -f "%s/state/drain/t-store.enabled"\ncat "%s/leases.json"\n' "$T" "$T" > "$T/bin/leases-off"; chmod +x "$T/bin/leases-off"
FB env FALLBACK_LEASES_CMD="$T/bin/leases-off" bash "$OPS/fallback.sh" poll > /dev/null 2>&1; sleep 1
{ [ ! -s "$T/drain.args" ] && [ ! -f "$T/state/drain/t-store.enabled" ]; } && pass "restart: the switch removed (rm <name>.enabled) during the lease read is not undone" || { fail "restart undid the switch"; cat "$T/drain.args"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
# a start that fails leaves no marker behind (a later normal drain would hold every unreviewed PR)
mkdir -p "$T/dies"; printf '#!/bin/sh\nexit 1\n' > "$T/dies/drain.sh"; chmod +x "$T/dies/drain.sh"; rm -f "$T/state/drain/t-store.reviewed-only"
FB env FALLBACK_DRAIN="$T/dies/drain.sh" FALLBACK_ALIVE_WAIT=1 bash "$OPS/fallback.sh" on > "$T/dies.out" 2>&1
{ grep -q 'NOT RUNNING' "$T/dies.out" && [ ! -f "$T/state/drain/t-store.reviewed-only" ] && [ ! -f "$T/state/drain/t-store.enabled" ]; } && pass "a loop that cannot start leaves neither the reviewed-only marker nor the switch behind" || { fail "failed start leftovers"; cat "$T/dies.out"; ls "$T/state/drain"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1

# a failed RESTART is fail-closed: the switch AND the reviewed-only marker stay (mode is on, so a launchd drain meanwhile must still hold unreviewed PRs)
FB bash "$OPS/fallback.sh" on >/dev/null 2>&1; K2="$(cat "$T/state/fallback/t-store.pid")"; kill "$K2"; sleep 1
FB env FALLBACK_DRAIN="$T/dies/drain.sh" FALLBACK_ALIVE_WAIT=1 bash "$OPS/fallback.sh" poll >/dev/null 2>&1
{ [ -f "$T/state/drain/t-store.reviewed-only" ] && [ -f "$T/state/drain/t-store.enabled" ] && [ "$(cat "$T/state/fallback/mode")" = on ]; } && pass "a restart that fails keeps the reviewed-only marker and the switch (fail-closed)" || { fail "failed restart dropped the marker"; ls "$T/state/drain"; }
# `on` with a loop that survived re-creates the marker and <name>.wanted, so the poll keeps it alive and a stray drain still obeys the guard
rm -f "$T/state/drain/t-store.reviewed-only" "$T/state/fallback/t-store.wanted"; FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
FB bash "$OPS/fallback.sh" on >/dev/null 2>&1; rm -f "$T/state/drain/t-store.reviewed-only" "$T/state/fallback/t-store.wanted"
FB bash "$OPS/fallback.sh" on > "$T/again.out" 2>&1
{ grep -q 't-store: already running' "$T/again.out" && [ -f "$T/state/drain/t-store.reviewed-only" ] && [ -f "$T/state/fallback/t-store.wanted" ]; } && pass "on with a surviving loop re-creates the reviewed-only marker and .wanted" || { fail "on with surviving loop"; cat "$T/again.out"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1
# the launchd plist of the foundation drain lists exactly the checks fallback.repos.json requires (PR sanity was missing)
python3 -I -c '
import json,plistlib,sys
ops=sys.argv[1]
plist=plistlib.load(open(ops+"/launchd/com.ebda.os.drain-ebda-foundation.plist","rb"))
got=json.loads(plist["EnvironmentVariables"]["DRAIN_REQUIRED_JSON"])
want=[r for r in json.load(open(ops+"/../config/fallback.repos.json"))["repos"] if r["name"]=="ebda-foundation"][0]["requiredJson"]
sys.exit(0 if got==want else 1)' "$OPS" && pass "the foundation drain plist's required checks equal fallback.repos.json (PR sanity included)" || fail "plist required checks differ from fallback.repos.json"

# the exec race behind main red run 49680055971: right after the loop was seen as the drain, one `ps` answers with an EMPTY command line (the child is inside perl's
# exec). `on` must not call a live loop "gone" and delete its state on one sample; it counts a loop as gone only when its pid is dead or it never shows as the drain.
mkdir -p "$T/psshim"; REAL_PS="$(command -v ps)"
cat > "$T/psshim/ps" <<EOF
#!/bin/bash
out="\$("$REAL_PS" "\$@")"; rc=\$?
case " \$* " in *" -o command= -p "*)
  if [ -f "$T/ps.glitch" ]; then
    if [ ! -f "$T/ps.seen" ]; then printf '%s' "\$out" | grep -q 'drain.sh' && : > "$T/ps.seen"
    elif [ ! -f "$T/ps.glitched" ]; then : > "$T/ps.glitched"; exit 0; fi
  fi ;;
esac
printf '%s\n' "\$out"; exit \$rc
EOF
chmod +x "$T/psshim/ps"
rm -f "$T/ps.seen" "$T/ps.glitched" "$T/state/drain/"*.stop; : > "$T/ps.glitch"; : > "$T/drain.args"
FB env PATH="$T/psshim:$T/bin:$PATH" bash "$OPS/fallback.sh" on > "$T/glitch.out" 2>&1
rm -f "$T/ps.glitch"
{ [ -f "$T/ps.glitched" ] && grep -q 't-store: drain started' "$T/glitch.out" && [ -f "$T/state/drain/t-store.enabled" ] && [ -s "$T/state/fallback/t-store.pid" ]; } && pass "one empty ps answer right after the loop was seen does not make 'on' call a live loop gone" || { fail "exec-race sample"; cat "$T/glitch.out"; ls "$T/state/drain" "$T/state/fallback"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1

# --- 9. iPhone Smart Punctuation: an em dash, an en dash or a minus sign where "--" was typed must still parse (2026-12-01: "/fallback on —hands —force" was rejected)
python3 -I -c '
import json,sys
now=int(sys.argv[1])
rows=[("d1","/fallback on —hands —force"),("d2","/fallback on –hands"),("d3","/fallback on −force"),("d4","/fallback on --hands --force"),("d5","/fallback on —hands —hands"),("d6","/fallback on ——hands")]
print(json.dumps({"items":[{"id":i,"text":t,"at":now-60000} for i,t in rows]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"; : > "$T/acks"
FB env FALLBACK_NOW_MS=$NOW FALLBACK_KEYCHAIN_CHECK_CMD=true bash "$OPS/fallback.sh" poll > "$T/dash.out" 2>&1
for id in d1 d2 d3 d4; do grep -q "$id" "$T/acks" && pass "poll: $id acked" || fail "poll: $id not acked"; done
{ [ "$(grep -c 'not a valid command' "$T/sent")" = 2 ]; } && pass "poll: only the duplicate-flag and double-dash forms are refused; em dash, en dash, minus sign and plain -- all parse" || { fail "dash grammar"; cat "$T/sent"; }
FB bash "$OPS/fallback.sh" off >/dev/null 2>&1

# --- 10. a stale installed copy says so in the Telegram reply (the installer records where the copy came from in .fallback-src)
cp -R "$OPS" "$T/opscopy"; rm -rf "$T/opscopy/tests"; cp "$OPS/fallback.sh" "$T/newsrc.sh"; echo '# a newer fallback.sh' >> "$T/newsrc.sh"
printf '%s\n' "$T/newsrc.sh" > "$T/opscopy/.fallback-src"
python3 -I -c '
import json,sys
print(json.dumps({"items":[{"id":"s1","text":"/fallback status","at":int(sys.argv[1])-60000}]}))' "$NOW" > "$T/inbox.json"
: > "$T/sent"
FB env FALLBACK_NOW_MS=$NOW bash "$T/opscopy/fallback.sh" poll > /dev/null 2>&1
grep -q 'installed fallback.sh differs from .*stale.*re-run os/install.sh' "$T/sent" && pass "a stale installed copy says so in its reply" || { fail "stale note"; cat "$T/sent"; }
mkdir -p "$T/srcops"; cp "$OPS/fallback.sh" "$OPS/drain.sh" "$T/srcops/"; echo '# newer' >> "$T/srcops/drain.sh"; printf '%s\n' "$T/srcops/fallback.sh" > "$T/opscopy/.fallback-src"; : > "$T/sent"
FB env FALLBACK_NOW_MS=$NOW bash "$T/opscopy/fallback.sh" poll > /dev/null 2>&1
grep -q 'installed drain.sh differs from .*stale' "$T/sent" && pass "a stale drain.sh beside a fresh fallback.sh is named too" || { fail "stale drain"; cat "$T/sent"; }
printf '%s\n' "$T/newsrc.sh" > "$T/opscopy/.fallback-src"
cp "$OPS/fallback.sh" "$T/newsrc.sh"; : > "$T/sent"
FB env FALLBACK_NOW_MS=$NOW bash "$T/opscopy/fallback.sh" poll > /dev/null 2>&1
grep -q 'stale' "$T/sent" && fail "an identical copy was called stale" || pass "an identical installed copy says nothing"

echo "fallback: $_pass passed, $_fail failed"
[ "$_fail" = 0 ]
