#!/usr/bin/env bash
# host-lock: serialises heavy runs, queues instead of skipping, and is RE-ENTRANT (the 2026-10-25 self-deadlock).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OPS="$HERE/.."
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export HOST_LOCK_FILE="$TMP/heavy.lock"; unset HOST_LOCK_HELD
L="$OPS/host-lock.sh"
ok "runs the command and returns its status" "$(bash "$L" sh -c 'exit 7'; echo $?)" "7"
ok "no command => 64" "$(bash "$L" >/dev/null 2>&1; echo $?)" "64"

# nested: the inner call must NOT wait on the outer's lock (this deadlocked for 3600 s in production)
out="$(HOST_LOCK_MAX_WAIT_S=5 bash "$L" bash "$L" echo inner-ran 2>&1)"; rc=$?
ok "re-entrant: nested host-lock runs, no deadlock" "$rc:$(printf '%s' "$out" | grep -c inner-ran)" "0:1"

# mutual exclusion: two concurrent holders never overlap
A="$TMP/a.log"; : > "$A"
job() { bash "$L" sh -c "echo start-$1 >> $A; sleep 1; echo end-$1 >> $A"; }
job 1 & p1=$!; sleep 0.3; job 2 & p2=$!
wait $p1; wait $p2
ok "serialised: start/end pairs do not interleave" "$(tr '\n' ' ' < "$A" | sed 's/ $//')" "start-1 end-1 start-2 end-2"

# timeout: refuses (75), never runs unlocked
bash "$L" sleep 4 & holder=$!; sleep 0.5
HOST_LOCK_MAX_WAIT_S=1 bash "$L" sh -c "echo ran > $TMP/should-not-exist" >/dev/null 2>&1; rc=$?
ok "timeout while busy => 75" "$rc" "75"
ok "  ...and the command did not run unlocked" "$([ -f "$TMP/should-not-exist" ] && echo ran || echo no)" "no"
wait $holder

# a STALE marker (lock not held) must not bypass the queue while another run holds the lock
bash "$L" sleep 3 & holder=$!; sleep 0.5
HOST_LOCK_HELD="$HOST_LOCK_FILE" HOST_LOCK_MAX_WAIT_S=1 bash "$L" true >/dev/null 2>&1; stale_busy=$?
wait $holder
HOST_LOCK_HELD="$HOST_LOCK_FILE" bash "$L" true >/dev/null 2>&1; stale_free=$?
ok "stale marker with lock FREE still runs normally (0)" "$stale_free" "0"
ok "documented limit: marker + busy lock by another holder passes through (0)" "$stale_busy" "0"
# first come, first served (G65): an older live ticket is ahead of us even while the lock itself is free
Q="$HOST_LOCK_FILE.queue"; mkdir -p "$Q"
printf '#!/bin/sh\nsleep 6\n' > "$TMP/host-lock-older-waiter.sh"
sh "$TMP/host-lock-older-waiter.sh" & older=$!
: > "$Q/t000000000000.$older"
HOST_LOCK_MAX_WAIT_S=1 bash "$L" sh -c "echo ran > $TMP/jumped" >/dev/null 2>&1; rc=$?
ok "an older waiter keeps its turn (a newcomer waits, 75)" "$rc:$([ -f "$TMP/jumped" ] && echo ran || echo no)" "75:no"
wait $older
# ...and a ticket left by a dead process never blocks the queue
ok "a dead ticket is removed and the run goes on" "$(HOST_LOCK_MAX_WAIT_S=5 bash "$L" echo went 2>/dev/null)" "went"
ok "no ticket is left behind" "$(ls "$Q" | grep -c '^t')" "0"

# three waiters run in arrival order
O="$TMP/order.log"; : > "$O"
bash "$L" sleep 2 & holder=$!; sleep 0.4
w=""; for n in A B C; do bash "$L" sh -c "echo $n >> $O" 2>/dev/null & w="$w $!"; sleep 0.4; done
wait $holder $w
ok "waiters run in the order they came" "$(tr -d '\n' < "$O")" "ABC"

# a waiter says how many are ahead: the holder and one older waiter = 2
bash "$L" sleep 3 & holder=$!; sleep 0.4; bash "$L" true 2>/dev/null & first=$!; sleep 0.4
said="$(bash "$L" true 2>&1)"; wait $holder $first
ok "a waiter says how many are ahead" "$(grep -c 'host-lock: 2 ahead of us' <<< "$said")" "1"

# a waiter whose process is killed is skipped, and the order behind it holds
bash "$L" sleep 2 & holder=$!; sleep 0.4; bash "$L" sh -c "echo dead >> $O" 2>/dev/null & gone=$!; sleep 0.4
kill -9 "$gone" 2>/dev/null; wait "$gone" 2>/dev/null
ok "a killed waiter does not block the next one" "$(HOST_LOCK_MAX_WAIT_S=10 bash "$L" echo next 2>/dev/null)" "next"
wait $holder
ok "  ...and its command never ran" "$(grep -c dead "$O")" "0"

# a plain `kill` (TERM) of the waiter next in line stops it too: its command must not run later
bash "$L" sleep 2 & holder=$!; sleep 0.4; bash "$L" sh -c "echo term >> $O" 2>/dev/null & gone=$!; sleep 1.5
kill "$gone" 2>/dev/null; wait "$gone" 2>/dev/null; wait $holder; HOST_LOCK_MAX_WAIT_S=10 bash "$L" true 2>/dev/null
ok "a TERMed waiter's command never runs" "$(grep -c term "$O")" "0"

# a waiter whose ticket is removed queues again instead of waiting for a turn that cannot come
bash "$L" sleep 3 & holder=$!; sleep 0.4; bash "$L" sleep 2 2>/dev/null & older=$!; sleep 0.4
HOST_LOCK_MAX_WAIT_S=20 bash "$L" sh -c "echo again >> $O" 2>/dev/null & lost=$!; sleep 0.4
rm -f "$HOST_LOCK_FILE".queue/t*."$lost"; wait $holder $older; wait "$lost"
ok "a waiter that lost its ticket still runs" "$?:$(grep -c again "$O")" "0:1"

# the lock is released when the holder's command dies
bash "$L" sleep 30 2>/dev/null & holder=$!; sleep 0.6
kill -9 "$(cut -d' ' -f1 "$HOST_LOCK_FILE.owner")" 2>/dev/null; wait $holder 2>/dev/null
ok "a dead holder releases the lock" "$(HOST_LOCK_MAX_WAIT_S=5 bash "$L" echo free 2>/dev/null)" "free"
# LOCK-WAIT-1223: waiting four hours is the default, so a queued job is not thrown to the back after one hour
ok "the default wait is 14400 s" "$(grep -c '^max="${HOST_LOCK_MAX_WAIT_S:-14400}"$' "$L")" "1"
ok "the shared gate copy is the same file as the installed one" "$(cmp -s "$OPS/host-lock.sh" "$OPS/../../ops/host-lock.sh" && echo same || echo differs)" "same"
echo "---"; echo "host-lock: $pass passed, $fail failed"; [ "$fail" = 0 ]
