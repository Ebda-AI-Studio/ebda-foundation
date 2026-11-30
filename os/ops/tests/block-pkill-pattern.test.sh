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
pkill-killall	bash -lc "killall node"
pkill-killall	sh -ec 'pkill x'
pkill-killall	zsh -xc "killall node"
pkill-killall	sudo bash -lc "pkill -f x"
pkill-killall	bash <<< "pkill -f x"
pkill-killall	env -S "pkill x"
pkill-killall	{ pkill x; }
pkill-killall	(pkill x)
pkill-killall	if true; then pkill x; fi
pkill-killall	! pkill x
pkill-killall	while true; do killall node; done
pkill-killall	time pkill x
pkill-killall	killall5
pkill-killall	skill -9 node
kill-nonliteral	for p in $(pgrep x); do kill $p; done
kill-nonliteral	pgrep x | while read p; do kill $p; done
dollar-command	P=pkill; $P x
dollar-command	P=pkill; ${P} x
dollar-command	a=pk; b=ill; $a$b x
dollar-command	P=pkill; "$P" x
inline-interpreter	python3 -c "import os; os.system('pkill -f x')"
inline-interpreter	node -e "require('child_process').execSync('killall node')"
inline-interpreter	perl -e 'system("pkill x")'
inline-interpreter	ruby -e 'system "killall node"'
inline-interpreter	awk 'BEGIN{system("pkill x")}'
inline-interpreter	osascript -e 'do shell script "killall node"'
inline-interpreter	python3 -c "import os; os.kill(-1, 9)"
inline-interpreter	python3 -c "import os;os.kill(0, 9)"
inline-interpreter	python3 -c "import subprocess; subprocess.run('kill -9 $(pgrep node)', shell=True)"
pipe-to-shell	echo "pkill -f x" | sh
pipe-to-shell	echo killall node | bash
pipe-to-shell	printf 'kill $(pgrep x)' | zsh
remote-kill	ssh host "pkill -f x"
remote-kill	docker exec c pkill x
remote-kill	su -c "killall node"
remote-kill	parallel pkill ::: x
remote-kill	busybox pkill x
remote-kill	sudo su -c 'pkill x'
remote-kill	kubectl exec p -- killall node
fuser-kill	fuser -k 3000/tcp
fuser-kill	fuser -km /dev/x
fuser-kill	sudo fuser -k 80/tcp
tmux-kill-server	tmux kill-server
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
grep -E "pkill|killall" file
rg 'pkill|killall' .
grep -rn "killall" os | head
python3 script.py
python3 -c "print('hi')"
node scripts/pkill.js
node -e "console.log(1)"
awk '{print $1}' file
ssh host ls
docker exec c ls
kill 123 2>/dev/null
kill -9 123 > /dev/null 2>&1
kill 123 &> /dev/null
echo "a | b"
for i in 1 2; do echo $i; done
(cd /tmp && ls)
{ echo hi; }
tmux ls
tmux kill-session -t mine
fuser 3000/tcp
echo hi | sh
printf 'echo hi' | bash
bash -lc "echo hello"
P=ls; $P /tmp
EOF
ok "ALLOW non-Bash tool" "$(echo '{"tool_name":"Write","tool_input":{"command":"pkill -f x"}}' | bash "$HOOK" >/dev/null 2>&1; echo "$?:-")" "0:-"
ok "ALLOW garbage stdin (fail open for non-kill)" "$(echo 'not json' | bash "$HOOK" >/dev/null 2>&1; echo "$?:-")" "0:-"
ok "ALLOW unparseable line that names no kill" "$(run 'echo "oops; ls')" "0:-"

# --- mutation: disable each rule in a temp copy; its fixtures must stop carrying its tag
for rule in pkill-killall kill-nonliteral xargs-kill find-exec-kill kill-negative kill-no-pid kill-zero lock-git-push unparseable-kill dollar-command inline-interpreter pipe-to-shell remote-kill fuser-kill tmux-kill-server; do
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
