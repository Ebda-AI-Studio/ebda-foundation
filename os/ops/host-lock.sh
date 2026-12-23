#!/usr/bin/env bash
# host-lock.sh <command...> - host-wide mutex for HEAVY test runs: only ONE full suite on this Mac at a time.
#
# WHY (2026-10-25). Several agents pushed in parallel and every pre-push ran the whole vitest suite (measured 105
# concurrent vitest processes) on a 16 GB host beside the CI runners: swap 3 of 4 GB, load 30+, the runners wedged on
# I/O and its ext4 corrupted three times in two days. The gate is never skipped; it QUEUES.
#
# ONE lock for everything heavy: ~/.claude/locks/heavy-test.lock (macOS lockf(1); no flock(1) on macOS; Linux falls
# back to flock on the same path). The kernel drops it when the holder dies, so a killed push never wedges the queue.
#
# FIRST COME, FIRST SERVED (G65). lockf and flock wake waiters in no set order, so later runs could starve an early
# one for 30 minutes and more. Each run now takes a numbered ticket in <lock>.queue/ and only the oldest LIVE ticket
# asks the kernel for the lock. A ticket whose process is gone is removed by the next waiter. A hand-written
# `lockf <lock> <cmd>` takes no ticket and is not queued.
#
# RE-ENTRANT (the 2026-10-25 deadlock): BSD lockf is not re-entrant. A manual "wrap git push in lockf" rule plus a
# pre-push hook taking the same lock made the push wait on its own parent for 3600 s. So the lock holder exports
# HOST_LOCK_HELD=<lockfile> to its child; a nested host-lock.sh sees the marker, VERIFIES the lock really is held
# (a stale marker inherited by a long-lived process must not bypass the queue) and runs the command directly.
#
# usage: host-lock.sh <command...>     env: HOST_LOCK_FILE (tests), HOST_LOCK_MAX_WAIT_S (14400: an hour threw waiting jobs back to the end of the line, 2026-12-23)
# exit: the command's status; 64 usage; 75 = timed out waiting or no lock tool (never runs unlocked, never skips)
set -uo pipefail
[ "$#" -gt 0 ] || { echo "host-lock: no command" >&2; exit 64; }
file="${HOST_LOCK_FILE:-$HOME/.claude/locks/heavy-test.lock}"
max="${HOST_LOCK_MAX_WAIT_S:-14400}"
mkdir -p "$(dirname "$file")"
if command -v lockf >/dev/null 2>&1; then
  try() { lockf -k -t 0 "$file" true 2>/dev/null; }
  run() { local w="$1"; shift; lockf -k -t "$w" "$file" sh -c "$inner" sh "$file" "$ticket" "$@"; }
  numbered() { lockf -k -t 60 "$queue/.seq.lock" sh -c "$take" sh "$queue" "$$"; }
elif command -v flock >/dev/null 2>&1; then
  touch "$file"
  try() { flock -n -E 75 "$file" true; }
  run() { local w="$1"; shift; flock -w "$w" -E 75 "$file" sh -c "$inner" sh "$file" "$ticket" "$@"; }
  numbered() { flock -w 60 "$queue/.seq.lock" sh -c "$take" sh "$queue" "$$"; }
else
  echo "host-lock: neither lockf nor flock is available; refusing to run the heavy gate unlocked" >&2; exit 75
fi
# inner: a waiter that was killed leaves its lockf behind, so first check the run that asked is still there; then leave the queue,
# record the owner (so a waiter can say who is ahead) and hand the marker to the child
inner='f=$1; kill -0 "${2##*.}" 2>/dev/null || { rm -f "$2"; exit 75; }; rm -f "$2"; shift 2;printf "%s %s %s\n" "$$" "$(date +%FT%T)" "$*" > "$f.owner" 2>/dev/null; HOST_LOCK_HELD=$f; export HOST_LOCK_HELD; exec "$@"'
# take: next number and its ticket file, both under one small lock, so no later number is visible before an earlier one
take='n=$(cat "$1/.seq" 2>/dev/null); n=$((${n:-0} + 1)); echo "$n" > "$1/.seq"; t=$(printf "%s/t%012d.%s" "$1" "$n" "$2"); : > "$t"; echo "$t"'

# already inside a holder? the marker only counts while the lock is genuinely held (try fails = busy = held by someone)
if [ "${HOST_LOCK_HELD:-}" = "$file" ] && ! try; then exec "$@"; fi

queue="$file.queue"
mkdir -p "$queue"
rm -f "$queue"/t*."$$" # a ticket with our own process number is left over from an older run: nobody else could remove it
ticket="$(numbered)"
[ -n "$ticket" ] && [ -f "$ticket" ] || { echo "host-lock: no queue ticket in $queue; refusing to run unlocked" >&2; exit 75; }
trap 'rm -f "$ticket"' EXIT
# No INT/TERM trap on purpose: bash holds a trap until the foreground lockf returns, so a killed waiter would live on and run its command.

# a ticket is dead when its process is gone, or the number now belongs to something else. A `ps` that says nothing proves neither.
alive() {
  local c
  kill -0 "$1" 2>/dev/null || return 1
  c="$(ps -p "$1" -o command= 2>/dev/null)"
  case "$c" in ''|*host-lock*) return 0 ;; esac
  return 1
}
# the oldest live ticket
first_ticket() {
  local t p
  for t in "$queue"/t*; do
    [ -e "$t" ] || continue
    p="${t##*.}"
    if alive "$p"; then printf '%s\n' "$t"; return 0; fi
    rm -f "$t"
  done
}

start=$SECONDS
timed_out() {
  echo "host-lock: waited ${max}s for the heavy-test lock; refusing to run unlocked or skip." >&2
  exit 75
}
# how many are in front of us: live tickets older than ours, plus the run that holds the lock now
ahead() {
  local t p n=0
  for t in "$queue"/t*; do
    [ -e "$t" ] || continue
    [ "$t" != "$ticket" ] || break
    p="${t##*.}"
    if alive "$p"; then n=$((n + 1)); fi
  done
  try || n=$((n + 1))
  echo "$n"
}
told=""
tell() {
  local n
  n="$(ahead)"
  [ "$n" -gt 0 ] && [ "$n" != "$told" ] || return 0
  [ -n "$told" ] || { [ -r "$file.owner" ] && echo "-> host-lock: running or last run: $(cut -c1-160 "$file.owner")" >&2; }
  told="$n"
  echo "-> host-lock: $n ahead of us for $file; this one queues (never skipped)." >&2
}
# one look a second, and the count (one `ps` per ticket) only when the front of the line changes: the host is busy enough
front=""
while :; do
  [ -f "$ticket" ] || ticket="$(numbered)" # removed by somebody: queue again rather than wait for a turn that cannot come
  now="$(first_ticket)"
  [ "$now" != "$ticket" ] || break
  if [ "$now" != "$front" ]; then front="$now"; tell; fi
  [ $((SECONDS - start)) -lt "$max" ] || timed_out
  sleep 1
done
tell
left=$((max - (SECONDS - start))); [ "$left" -ge 0 ] || left=0
run "$left" "$@"; rc=$?
# 75 with the ticket still there = the lock was never taken (the command removes it first)
[ "$rc" -eq 75 ] && [ -e "$ticket" ] && timed_out
exit "$rc"
