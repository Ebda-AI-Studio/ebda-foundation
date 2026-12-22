#!/usr/bin/env bash
# Test for reap-orphan-sdk-claude.sh (and its hourly entry) against a saved process table; nothing real is ever killed (REAP_KILL_CMD=echo).
set -uo pipefail
OPS="$(cd "$(dirname "$0")/.." && pwd)"
S="$OPS/reap-orphan-sdk-claude.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
B="/opt/py/lib/python/site-packages/claude_agent_sdk/_bundled/claude"
M="--system-prompt You are a senior application-security engineer performing a deep security review"
cat > "$T/ps" <<EOF
 101     1  02:10:05 $B $M
 102     1     35:00 $B $M
 103     1     05:00 $B $M
 104  9999  02:10:05 $B $M
 105     1  02:10:05 $B --system-prompt something else entirely
 106     1  02:10:05 /usr/bin/python3 other.py $M
 107     1  1-03:00:00 $B $M
EOF
out="$(REAP_PS_FILE="$T/ps" REAP_KILL_CMD=echo bash "$S")"
for want in 101 102 107; do grep -q "pid=$want " <<<"$out" && ok "pid $want (orphan, bundled binary, marker, old enough) is found" || no "pid $want was not found: $out"; done
for skip in 103 104 105 106; do grep -q "pid=$skip " <<<"$out" && no "pid $skip must NOT be reaped (young / has a parent / no marker / other binary)" || ok "pid $skip is left alone"; done
grep -q "3 orphan(s) found, dry run: nothing killed" <<<"$out" && ok "dry run is the default and says nothing was killed" || no "dry run line missing: $out"
out="$(REAP_PS_FILE="$T/ps" REAP_KILL_CMD=echo bash "$S" --apply)"
for want in 101 102 107; do grep -q -- "-TERM $want" <<<"$out" && ok "--apply sends TERM to $want" || no "no TERM for $want: $out"; done
grep -q -- "-TERM 10[3456]" <<<"$out" && no "--apply touched a process it must not" || ok "--apply touches only the three orphans"
grep -q "3 orphan(s) reaped" <<<"$out" && ok "--apply reports the reaped count" || no "apply line missing: $out"
printf ' 201     1  02:10:05 /usr/bin/other\n' > "$T/ps-none"
out="$(REAP_PS_FILE="$T/ps-none" REAP_KILL_CMD=echo bash "$S" --apply 2>&1)"; rc=$?
[ "$rc" = 0 ] && grep -q "0 orphan(s) reaped" <<<"$out" && ok "--apply with nothing to reap exits 0 (the empty-array case that broke the first launchd run)" || no "empty --apply failed (rc=$rc): $out"
# the hourly entry: one count line per run; the stop file stops it
mkdir -p "$T/home"
HOME="$T/home" REAP_PS_FILE="$T/ps-none" REAP_KILL_CMD=echo bash "$OPS/reap-orphan-sdk-claude-run.sh"
LOG="$T/home/.claude/logs/reap-orphan-sdk-claude.log"
grep -q "0 orphan(s) reaped" "$LOG" && ok "the hourly run logs its count" || no "no count line in the log"
touch "$T/home/.claude/stop/reap-orphan-sdk-claude.stop"
HOME="$T/home" REAP_PS_FILE="$T/ps" REAP_KILL_CMD=echo bash "$OPS/reap-orphan-sdk-claude-run.sh"
tail -1 "$LOG" > "$T/last"
grep -q "stopped (stop file present)" "$T/last" && ok "the stop file stops the run" || no "stop file ignored: $(cat "$T/last")"
echo "reap-orphan-sdk-claude: $p passed, $f failed"
[ "$f" = 0 ]
