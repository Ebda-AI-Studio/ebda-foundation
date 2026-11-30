#!/usr/bin/env bash
# block-pkill-pattern: every kill-by-name/pattern/group/all form is DENIED with its own rule tag; only `kill [-SIG] <numeric pid>` stays legal.
# Each rule has fixtures that must carry ITS tag, and a MUTATION run disables that rule in a temp copy of the hook and proves its fixtures stop matching.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OPS="$HERE/.."
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
HOOK="$OPS/hooks/block-pkill-pattern.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
payload() { python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1"; }
# run <hook> <command> -> "rc:tag" (tag = the [rule] in stderr or -)
runh() { local h="$1" err rc; err="$(payload "$2" | bash "$h" 2>&1 >/dev/null)"; rc=$?; printf '%s:%s' "$rc" "$(printf '%s' "$err" | sed -n 's/^BLOCKED \[\([a-z-]*\)\].*/\1/p' | head -1 | grep . || echo -)"; }
run() { runh "$HOOK" "$1"; }

# --- fixtures: rule<TAB>command (each MUST be denied with that rule's tag)
cat > "$T/deny.tsv" <<'EOF'
pkill-killall	pkill -f "x"
pkill-killall	pkill node
pkill-killall	killall node
pkill-killall	/usr/bin/pkill -f x
pkill-killall	sudo pkill -f x
pkill-killall	sudo -u root pkill -f x
pkill-killall	FOO=1 pkill x
pkill-killall	env -i FOO=1 pkill x
pkill-killall	nohup pkill x
pkill-killall	timeout 5 pkill x
pkill-killall	ls && pkill -f x
pkill-killall	ls; pkill -f x
pkill-killall	ls;pkill x
pkill-killall	ls || killall x
pkill-killall	ls | pkill x
pkill-killall	ls & pkill x
pkill-killall	bash -c "pkill -f x"
pkill-killall	sh -c 'echo hi; killall node'
pkill-killall	sudo bash -c "pkill -f x"
pkill-killall	eval "pkill -f x"
pkill-killall	echo $(pkill x)
pkill-killall	echo `killall node`
kill-nonliteral	kill $(pgrep node)
kill-nonliteral	kill -9 $(pgrep -f vitest)
kill-nonliteral	kill `pgrep node`
kill-nonliteral	kill $PID
kill-nonliteral	kill -9 ${PIDS}
kill-nonliteral	kill %1
kill-nonliteral	kill 123 abc
xargs-kill	pgrep node | xargs kill
xargs-kill	pgrep node | xargs kill -9
xargs-kill	pgrep node | xargs -r kill
xargs-kill	pgrep node | xargs -r -n1 kill -9
xargs-kill	ps aux | awk '{print $2}' | sudo xargs kill
xargs-kill	pgrep x | xargs pkill
find-exec-kill	find /tmp -name x -exec kill {} +
find-exec-kill	find /tmp -exec pkill x {} ;
kill-negative	kill -9 -1
kill-negative	kill -KILL -1
kill-negative	kill -- -1
kill-negative	kill -9 -12345
kill-negative	sudo kill -9 -1
kill-no-pid	kill -1
kill-no-pid	kill -9
kill-no-pid	kill
kill-no-pid	kill -s KILL
kill-zero	kill 0
kill-zero	kill -9 0
kill-zero	/bin/kill 0
lock-git-push	lockf -k /tmp/heavy-test.lock git push origin main
lock-git-push	flock /tmp/x.lock git -C repo push
EOF
n=0
while IFS=$'\t' read -r rule cmd; do
  [ -n "$rule" ] || continue; n=$((n+1))
  ok "DENY [$rule] $cmd" "$(run "$cmd")" "2:$rule"
done < "$T/deny.tsv"
# newline chains are denied too (a literal newline cannot sit in the TSV)
ok "DENY [pkill-killall] newline chain" "$(run $'ls\npkill -f x')" "2:pkill-killall"
ok "DENY [kill-negative] newline chain" "$(run $'echo hi\nkill -9 -1')" "2:kill-negative"
# an unparseable line that names pkill still fails closed
ok "DENY [unparseable-kill] unbalanced quote + pkill" "$(run 'echo "oops; pkill -f x')" "2:unparseable-kill"

# --- allow cases (rc 0)
while IFS=$'\t' read -r cmd; do
  [ -n "$cmd" ] || continue
  ok "ALLOW $cmd" "$(run "$cmd")" "0:-"
done <<'EOF'
kill 12345
kill -9 12345
kill -KILL 12345 6789
kill -s TERM 4242
kill -n 9 4242
kill -SIGTERM 77
/bin/kill 12345
/usr/bin/kill -9 12345
sudo kill 12345
kill -l
git push origin feat/x
lockf -k /tmp/heavy-test.lock npm test
git commit -m "never pkill -f"
git commit -m "kill -9 -1 is forbidden"
echo "use pkill carefully"
grep -rn pkill os
pgrep -f vitest
ps aux | grep node
xargs echo hi
find /tmp -name x -exec rm {} +
bash -c "echo hello"
EOF
ok "ALLOW non-Bash tool" "$(echo '{"tool_name":"Write","tool_input":{"command":"pkill -f x"}}' | bash "$HOOK" >/dev/null 2>&1; echo "$?:-")" "0:-"
ok "ALLOW garbage stdin (fail open for non-kill)" "$(echo 'not json' | bash "$HOOK" >/dev/null 2>&1; echo "$?:-")" "0:-"
ok "ALLOW unparseable line that names no kill" "$(run 'echo "oops; ls')" "0:-"

# --- mutation: disable each rule in a temp copy; its fixtures must stop carrying its tag
for rule in pkill-killall kill-nonliteral xargs-kill find-exec-kill kill-negative kill-no-pid kill-zero lock-git-push unparseable-kill; do
  M="$T/mut-$rule.sh"
  sed "s/deny(\"$rule\"/(lambda *a: None)(\"$rule\"/" "$HOOK" > "$M"
  if cmp -s "$M" "$HOOK"; then ok "MUTATION [$rule] the rule exists in the hook" "no" "yes"; continue; fi
  total=0; still=0
  if [ "$rule" = unparseable-kill ]; then fixtures=$'echo "oops; pkill -f x'; else fixtures="$(awk -F'\t' -v r="$rule" '$1==r{print $2}' "$T/deny.tsv")"; fi
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue; total=$((total+1))
    [ "$(runh "$M" "$cmd")" = "2:$rule" ] && still=$((still+1))
  done <<< "$fixtures"
  ok "MUTATION [$rule] disabled -> none of its $total fixtures is denied by that rule any more" "$still" "0"
done
echo "---"; echo "block-pkill-pattern: $pass passed, $fail failed ($n deny fixtures)"; [ "$fail" = 0 ]
