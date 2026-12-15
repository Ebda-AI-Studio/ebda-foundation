#!/usr/bin/env bash
# block-pkill-pattern: every kill-by-name/pattern/group/all form is DENIED with its own rule tag; only `kill [-SIG] <numeric pid>` stays legal.
# Each rule has fixtures that must carry ITS tag, and a MUTATION run disables that rule in a temp copy of the hook and proves its fixtures stop matching.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OPS="$HERE/.."
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
HOOK="$OPS/hooks/block-pkill-pattern.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
payload() { python3 -c 'import json,os,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"cwd":os.environ.get("TCWD") or os.getcwd()}))' "$1"; }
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

# --- script FILES (FIX-KILL-GUARD-2): running a file whose contents hold a kill form is denied, and the message names the file. Real files written here; never executed.
S="$T/files"; mkdir -p "$S"
printf '#!/bin/sh\necho hi\npkill -f x\n' > "$S/bad.sh"; chmod +x "$S/bad.sh"
printf 'echo start\nbash %s/bad.sh\n' "$S" > "$S/outer.sh"
printf 'import os\nos.system("pkill -f x")\n' > "$S/bad.py"
printf 'require("child_process").execSync("killall node");\n' > "$S/bad.js"
printf '#!/usr/bin/env python3\nimport subprocess\nsubprocess.run("pkill -f x", shell=True)\n' > "$S/bad-shebang"; chmod +x "$S/bad-shebang"
printf 'import os\nos.kill(-1, 9)\n' > "$S/bad2.py"
printf '#!/bin/sh\necho hello\nkill $$ 2>/dev/null || true\n' > "$S/good.sh"; chmod +x "$S/good.sh"
printf 'import os\nprint(os.getpid())  # we never pkill anything here\n' > "$S/good.py"
printf 'console.log("killall is forbidden, see the guard");\n' > "$S/good.js"
printf 'cat <<EOT\npkill is only documented here\nEOT\n' > "$S/doc-heredoc.sh"
printf 'echo hi\n\0\0pkill -f x\n' > "$S/binary.bin"
python3 -c 'import sys; open(sys.argv[1],"w").write("echo hi\n" + "# pad\n" * 60000 + "p" + "kill -f x\n")' "$S/huge.sh"   # the word is split so this test file itself passes the guard
filedeny() { # rule label command ; the stderr must also name the file
  local rule="$1" label="$2" cmd="$3" out; out="$(payload "$cmd" | bash "$HOOK" 2>&1 >/dev/null)"; local rc=$?
  ok "FILE DENY [$rule] $label" "$rc:$(printf '%s' "$out" | sed -n 's/^BLOCKED \[\([a-z-]*\)\].*/\1/p' | head -1):$(printf '%s' "$out" | grep -c 'in script')" "2:$rule:1"
}
filedeny pkill-killall "bash file"            "bash $S/bad.sh"
filedeny pkill-killall "sh file"              "sh $S/bad.sh"
filedeny pkill-killall "zsh file"             "zsh $S/bad.sh"
filedeny pkill-killall "bash -x file"         "bash -x $S/bad.sh"
filedeny pkill-killall "source file"          "source $S/bad.sh"
filedeny pkill-killall "dot file"             ". $S/bad.sh"
filedeny pkill-killall "path-executable"      "$S/bad.sh"
filedeny pkill-killall "sudo bash file"       "sudo bash $S/bad.sh"
filedeny pkill-killall "after cd and &&"      "cd /tmp && bash $S/bad.sh"
filedeny pkill-killall "nested: outer runs bad" "bash $S/outer.sh"
filedeny script-file   "python file"          "python3 $S/bad.py"
filedeny script-file   "python -u file"       "python3 -u $S/bad.py"
filedeny script-file   "node file"            "node $S/bad.js"
filedeny script-file   "python os.kill(-1)"   "python3 $S/bad2.py"
filedeny script-file   "shebang python by path" "$S/bad-shebang"
out="$(TCWD="$S" payload "bash bad.sh" | TCWD="$S" bash "$HOOK" 2>&1 >/dev/null)"; ok "FILE DENY relative path resolved against the payload cwd" "$(printf '%s' "$out" | sed -n 's/^BLOCKED \[\([a-z-]*\)\].*/\1/p' | head -1).$(printf '%s' "$out" | grep -c 'in script bad.sh')" "pkill-killall.1"
# same command writes then runs (the file does not exist yet)
ok "SAME-CMD DENY printf > f; bash f"   "$(run "printf 'pkill -f x\\n' > $S/new1.sh; bash $S/new1.sh")" "2:pkill-killall"
ok "SAME-CMD DENY echo > f && sh f"     "$(run "echo 'killall node' > $S/new2.sh && sh $S/new2.sh")" "2:pkill-killall"
ok "SAME-CMD DENY tee f; ./f"           "$(run "printf 'pkill x' | tee $S/new3.sh; chmod +x $S/new3.sh; $S/new3.sh")" "2:pkill-killall"
ok "SAME-CMD DENY >> then source"       "$(run "printf 'pkill x' >> $S/new4.sh; source $S/new4.sh")" "2:pkill-killall"
ok "SAME-CMD DENY write then python"    "$(run "printf 'import os; os.system(\"pkill x\")' > $S/new5.py; python3 $S/new5.py")" "2:script-file"
# allow
ok "FILE ALLOW harmless shell file (kills only its own pid variable)" "$(run "bash $S/good.sh")" "0:-"
ok "FILE ALLOW harmless python file (the word only in a comment)"     "$(run "python3 $S/good.py")" "0:-"
ok "FILE ALLOW harmless node file (the word only in a message)"       "$(run "node $S/good.js")" "0:-"
ok "FILE ALLOW kill form only inside a data heredoc of the script"    "$(run "bash $S/doc-heredoc.sh")" "0:-"
ok "FILE ALLOW missing file, nothing written by this command"         "$(run "bash $S/missing.sh")" "0:-"
ok "FILE ALLOW a directory"                                           "$(run "bash $S")" "0:-"
ok "FILE ALLOW binary file (NUL bytes) is not scanned"                "$(run "bash $S/binary.bin")" "0:-"
ok "FILE DENY a 420 KB script is scanned in full (the kill form is at its end)" "$(run "bash $S/huge.sh")" "2:pkill-killall"
python3 -c 'import sys; open(sys.argv[1],"w").write("echo hi\n" + "# pad pad pad pad pad pad pad pad pad pad pad pad pad pad\n" * 90000)' "$S/huge2.sh"
ok "FILE DENY a text script above 4 MB cannot be scanned: refused, fail closed" "$(run "bash $S/huge2.sh")" "2:script-file"

# --- review hold on #242: option clusters with a value, cd tracking, stdin sources, globs, cp/mv/ln, bash -n
printf 'echo hi\npkill -f x\n' > "$S/ba.sh"; mkdir -p "$S/sub"; printf 'pkill -f x\n' > "$S/sub/rel.sh"; printf 'pkill -f x\n' > "$S/mvsrc.sh"
for opt in "-o pipefail" "-eo pipefail" "-euo pipefail" "+o noclobber" "-O extglob" "-x -o errexit"; do
  ok "OPT-VALUE DENY bash $opt FILE" "$(run "bash $opt $S/bad.sh")" "2:pkill-killall"
done
ok "CD DENY cd DIR && bash rel.sh"          "$(run "cd $S/sub && bash rel.sh")" "2:pkill-killall"
ok "CD DENY pushd DIR; bash rel.sh"         "$(run "pushd $S/sub; bash rel.sh")" "2:pkill-killall"
ok "CD DENY (cd DIR; bash rel.sh)"          "$(run "(cd $S/sub; bash rel.sh)")" "2:pkill-killall"
ok "CD DENY cd DIR; ./rel.sh style source"  "$(run "cd $S/sub; source rel.sh")" "2:pkill-killall"
ok "CD ALLOW the cd is scoped to the subshell: rel.sh is not in the cwd afterwards" "$(run "(cd $S/sub); bash rel.sh")" "0:-"
ok "STDIN DENY bash < f"                    "$(run "bash < $S/bad.sh")" "2:pkill-killall"
ok "STDIN DENY bash -s < f"                 "$(run "bash -s < $S/bad.sh")" "2:pkill-killall"
ok "STDIN DENY bash /dev/stdin < f"         "$(run "bash /dev/stdin < $S/bad.sh")" "2:pkill-killall"
ok "STDIN DENY cat f | bash"                "$(run "cat $S/bad.sh | bash")" "2:pkill-killall"
ok "STDIN DENY cat f | sh"                  "$(run "cat $S/bad.sh | sh")" "2:pkill-killall"
ok "STDIN DENY cat f | zsh"                 "$(run "cat $S/bad.sh | zsh")" "2:pkill-killall"
ok "STDIN DENY bash <(cat f)"               "$(run "bash <(cat $S/bad.sh)")" "2:pkill-killall"
ok "STDIN DENY source <(cat f)"             "$(run "source <(cat $S/bad.sh)")" "2:pkill-killall"
ok "STDIN DENY xargs bash < f"              "$(run "xargs bash < $S/bad.sh")" "2:pkill-killall"
ok "STDIN ALLOW bash < harmless file"       "$(run "bash < $S/good.sh")" "0:-"
ok "STDIN ALLOW cat harmless file | bash"   "$(run "cat $S/good.sh | bash")" "0:-"
ok "GLOB DENY bash ?-glob"                  "$(run "bash $S/bad.s?")" "2:pkill-killall"
ok "GLOB DENY bash *-glob (matches bad.sh)" "$(run "bash $S/ba*.sh")" "2:pkill-killall"
ok "GLOB DENY bash [a] class"               "$(run "bash $S/b[a]d.sh")" "2:pkill-killall"
ok "GLOB DENY bash {a,b} braces"            "$(run "bash $S/{good,bad}.sh")" "2:pkill-killall"
ok "GLOB DENY python ?-glob"                "$(run "python3 $S/bad.p?")" "2:script-file"
ok "GLOB ALLOW glob matching only a harmless file" "$(run "bash $S/go*.sh")" "0:-"
ok "GLOB ALLOW glob with no match"          "$(run "bash $S/nomatch*.sh")" "0:-"
ok "GLOB ALLOW unexpandable substitution word (stated residual)" "$(run "bash $S/\$(echo bad).sh")" "0:-"
ok "COPY DENY cp SRC DST; bash DST"         "$(run "cp $S/bad.sh $S/copy1.sh; bash $S/copy1.sh")" "2:pkill-killall"
ok "COPY DENY cp -f && bash DST"            "$(run "cp -f $S/bad.sh $S/copy2.sh && bash $S/copy2.sh")" "2:pkill-killall"
ok "COPY DENY mv SRC DST; bash DST"         "$(run "mv $S/mvsrc.sh $S/mvdst.sh; bash $S/mvdst.sh")" "2:pkill-killall"
ok "COPY DENY ln -s SRC DST; bash DST"      "$(run "ln -s $S/bad.sh $S/link1.sh; bash $S/link1.sh")" "2:pkill-killall"
ok "COPY DENY cp then ./DST path-executable" "$(run "cp $S/bad.sh $S/copy3.sh; chmod +x $S/copy3.sh; $S/copy3.sh")" "2:pkill-killall"
ok "COPY ALLOW cp of a harmless script"     "$(run "cp $S/good.sh $S/copy4.sh; bash $S/copy4.sh")" "0:-"
ok "SYNTAX ALLOW bash -n FILE (no execution)" "$(run "bash -n $S/bad.sh")" "0:-"
ok "SYNTAX ALLOW sh -n FILE"                "$(run "sh -n $S/bad.sh")" "0:-"
ok "SYNTAX ALLOW bash -xn FILE"             "$(run "bash -xn $S/bad.sh")" "0:-"
ok "COMMENT ALLOW a kill form after # is prose"   "$(run 'ls /tmp # then pkill -f x would be wrong')" "0:-"
ok "COMMENT DENY a # inside quotes is not a comment" "$(run 'echo "a # b"; pkill -f x')" "2:pkill-killall"
ok "QUOTE ALLOW a quote opened inside a double-quoted substitution does not close the outer string" "$(run 'echo "$(echo '"'"'a "b'"'"')" done')" "0:-"

# --- #242 follow-up (canary): write-then-run in ONE command with printf \n escapes, ; && separators, quoted payloads; copy-then-run via cat / tee / dd / install; --rcfile; more shells
printf '#!/bin/sh\necho ok\n' > "$S/good2.sh"
CAN="printf '#!/bin/bash\\npkill -f \"zz-nonexistent-canary-6666\"\\n' > $S/can1.sh; bash $S/can1.sh"
ok "WRITE-RUN DENY the canary: printf with \\n escapes, quoted payload, ; separator" "$(run "$CAN")" "2:pkill-killall"
ok "WRITE-RUN DENY printf %s"               "$(run "printf '%s' 'pkill -f x' > $S/can2.sh && bash $S/can2.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY echo -e with \\n"        "$(run "echo -e '#!/bin/sh\\npkill -f x' > $S/can3.sh; sh $S/can3.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY && chain"                "$(run "printf 'echo a\\nkillall node\\n' > $S/can4.sh && chmod +x $S/can4.sh && $S/can4.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY octal-escaped word"      "$(run "printf '\\160kill -f x' > $S/can5.sh; bash $S/can5.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY hex-escaped word"        "$(run "printf '\\x70kill -f x' > $S/can6.sh; bash $S/can6.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY heredoc to file then run" "$(run "cat > $S/can7.sh <<'EOT'
echo a
pkill -f x
EOT
bash $S/can7.sh")" "2:pkill-killall"
ok "WRITE-RUN DENY python writes the file (inline code names the word after a \\n)" "$(run "python3 -c \"open('$S/can8.sh','w').write('echo a\\\\npkill -f x')\"; bash $S/can8.sh")" "2:inline-interpreter"
ok "WRITE-RUN ALLOW a harmless payload with \\n escapes" "$(run "printf '#!/bin/sh\\necho hi\\n' > $S/can9.sh; bash $S/can9.sh")" "0:-"
ok "COPY2 DENY cat SRC > DST; bash DST"     "$(run "cat $S/bad.sh > $S/d1.sh; bash $S/d1.sh")" "2:pkill-killall"
ok "COPY2 DENY cat SRC >> DST && bash DST"  "$(run "cat $S/bad.sh >> $S/d1b.sh && bash $S/d1b.sh")" "2:pkill-killall"
ok "COPY2 DENY tee DST < SRC; bash DST"     "$(run "tee $S/e1.sh < $S/bad.sh >/dev/null; bash $S/e1.sh")" "2:pkill-killall"
ok "COPY2 DENY cat SRC | tee DST; bash DST" "$(run "cat $S/bad.sh | tee $S/e2.sh; bash $S/e2.sh")" "2:pkill-killall"
ok "COPY2 DENY dd if=SRC of=DST; bash DST"  "$(run "dd if=$S/bad.sh of=$S/d2.sh; bash $S/d2.sh")" "2:pkill-killall"
ok "COPY2 DENY install SRC DST; bash DST"   "$(run "install $S/bad.sh $S/d3.sh; bash $S/d3.sh")" "2:pkill-killall"
ok "COPY2 ALLOW cat of a harmless script then run it" "$(run "cat $S/good.sh > $S/d4.sh; bash $S/d4.sh")" "0:-"
ok "RCFILE DENY bash --rcfile SKIPPED-VALUE then the real script" "$(run "bash --rcfile $S/good.sh $S/bad.sh")" "2:pkill-killall"
ok "RCFILE DENY the rc file itself is run"  "$(run "bash --rcfile $S/bad.sh -i")" "2:pkill-killall"
ok "RCFILE DENY --rcfile=FILE"              "$(run "bash --rcfile=$S/bad.sh -i")" "2:pkill-killall"
ok "RCFILE DENY --init-file FILE"           "$(run "bash --init-file $S/bad.sh -i")" "2:pkill-killall"
ok "RCFILE ALLOW harmless rc file and script" "$(run "bash --rcfile $S/good.sh $S/good2.sh")" "0:-"
for sh in "busybox sh" "busybox ash" "tcsh" "csh" "rbash" "ash" "mksh"; do
  ok "SHELLS DENY $sh FILE"                 "$(run "$sh $S/bad.sh")" "2:pkill-killall"
done
ok "SHELLS DENY busybox sh -c CODE"         "$(run "busybox sh -c 'pkill -f x'")" "2:pkill-killall"
ok "SHELLS DENY env -S \"bash FILE\""       "$(run "env -S \"bash $S/bad.sh\"")" "2:pkill-killall"
ok "SHELLS ALLOW csh and busybox on a harmless file" "$(run "csh $S/good2.sh; busybox sh $S/good2.sh")" "0:-"

# --- #243 review hold: heredoc interpreter bodies, appends after a copy / truncate, install options, dd here-string, cat of many sources, env -S words, comment-aware payloads
ok "HEREDOC-PY DENY python3 - <<EOF writes a script naming the word" "$(run "python3 - <<EOF
open('$S/h1.sh','w').write('pkill -f x')
EOF
bash $S/h1.sh")" "2:inline-interpreter"
ok "HEREDOC-PY DENY python3 <<EOF (no dash)" "$(run "python3 <<EOF
import os
os.system('killall node')
EOF")" "2:inline-interpreter"
ok "HEREDOC-PY DENY node here-string"       "$(run "node <<< \"require('child_process').execSync('pkill x')\"")" "2:inline-interpreter"
ok "HEREDOC-PY ALLOW python3 - <<EOF with harmless code" "$(run "python3 - <<EOF
print('hello')
EOF")" "0:-"
ok "APPEND DENY cp OK f && echo WORD >> f && bash f" "$(run "cp $S/good2.sh $S/ap1.sh && echo 'pkill -f x' >> $S/ap1.sh && bash $S/ap1.sh")" "2:pkill-killall"
ok "APPEND DENY cp OK f && printf escapes >> f"        "$(run "cp $S/good2.sh $S/ap2.sh && printf 'echo a\\nkillall node\\n' >> $S/ap2.sh; bash $S/ap2.sh")" "2:pkill-killall"
ok "APPEND DENY truncate then append"                  "$(run "> $S/ap3.sh; echo 'pkill -f x' >> $S/ap3.sh; bash $S/ap3.sh")" "2:pkill-killall"
ok "APPEND DENY two appends, the second has the word"  "$(run "echo 'echo a' >> $S/ap5.sh; echo 'pkill x' >> $S/ap5.sh; bash $S/ap5.sh")" "2:pkill-killall"
ok "APPEND ALLOW cp OK f && echo harmless >> f"        "$(run "cp $S/good2.sh $S/ap4.sh && echo 'echo more' >> $S/ap4.sh && bash $S/ap4.sh")" "0:-"
ok "INSTALL DENY install -m 755 SRC DST"   "$(run "install -m 755 $S/bad.sh $S/in1.sh; bash $S/in1.sh")" "2:pkill-killall"
ok "INSTALL DENY install -o -g -m SRC DST" "$(run "install -o root -g wheel -m 0755 $S/bad.sh $S/in2.sh; bash $S/in2.sh")" "2:pkill-killall"
ok "DD DENY dd of=DST <<< WORD; bash DST"  "$(run "dd of=$S/dd1.sh <<< 'pkill -f x'; bash $S/dd1.sh")" "2:pkill-killall"
ok "CAT-ALL DENY cat OK BAD > DST; bash DST" "$(run "cat $S/good.sh $S/bad.sh > $S/ct1.sh; bash $S/ct1.sh")" "2:pkill-killall"
ok "CAT-ALL ALLOW cat OK OK > DST; bash DST" "$(run "cat $S/good.sh $S/good2.sh > $S/ct2.sh; bash $S/ct2.sh")" "0:-"
ok "ENV-S DENY env -S 'bash -e' FILE"        "$(run "env -S 'bash -e' $S/bad.sh")" "2:pkill-killall"
ok "ENV-S DENY /usr/bin/env -S bash -e FILE" "$(run "/usr/bin/env -S bash -e $S/bad.sh")" "2:pkill-killall"
ok "ENV-S DENY env -S 'bash -o pipefail' FILE" "$(run "env -S 'bash -o pipefail' $S/bad.sh")" "2:pkill-killall"
ok "ENV-S DENY relative file after env -S words"  "$(run "cd $S && env -S 'bash -e' bad.sh")" "2:pkill-killall"
ok "ENV-S ALLOW env -S 'bash -e' harmless FILE" "$(run "env -S 'bash -e' $S/good.sh")" "0:-"
ok "PAYLOAD-FP ALLOW the word only in a comment of the written script" "$(run "printf '#!/bin/bash\\n# do not pkill\\necho hi\\n' > $S/g1.sh; bash $S/g1.sh")" "0:-"
ok "PAYLOAD-FP ALLOW the word only inside an echoed string"           "$(run "printf 'echo \"pkill is banned\"\\n' > $S/g2.sh; bash $S/g2.sh")" "0:-"

# --- #243 review hold 2: ANSI-C $'..' bodies and group / subshell redirects
ok "ANSI-C DENY echo \$'WORD x' > f; bash f (no shebang)"   "$(run "echo \$'pkill x' > $S/an1.sh; bash $S/an1.sh")" "2:pkill-killall"
ok "ANSI-C DENY printf \$'WORD x\\n' > f; bash f"          "$(run "printf \$'pkill x\\n' > $S/an2.sh; bash $S/an2.sh")" "2:pkill-killall"
ok "ANSI-C DENY echo \$'#!/bin/bash\\nWORD x' > f; bash f"   "$(run "echo \$'#!/bin/bash\\nkillall node' > $S/an3.sh; bash $S/an3.sh")" "2:pkill-killall"
ok "ANSI-C DENY \$'WORD' as the command word itself"        "$(run "\$'pkill' -f x")" "2:pkill-killall"
ok "ANSI-C ALLOW \$'..' body with harmless text"            "$(run "echo \$'echo hi\\nls' > $S/an4.sh; bash $S/an4.sh")" "0:-"
ok "GROUP DENY { echo WORD; } > f; bash f"                  "$(run "{ echo 'pkill x'; } > $S/gr1.sh; bash $S/gr1.sh")" "2:pkill-killall"
ok "GROUP DENY { echo killall; } > f; sh f"                 "$(run "{ echo 'killall x'; } > $S/gr2.sh; sh $S/gr2.sh")" "2:pkill-killall"
ok "GROUP DENY two echoes + shebang in a { } group"         "$(run "{ echo '#!/bin/bash'; echo 'pkill -f x'; } > $S/gr3.sh; bash $S/gr3.sh")" "2:pkill-killall"
ok "GROUP DENY ( echo WORD ) > f; bash f"                   "$(run "(echo 'pkill x') > $S/gr4.sh; bash $S/gr4.sh")" "2:pkill-killall"
ok "GROUP DENY { } >> f appends to a copy"                  "$(run "cp $S/good2.sh $S/gr5.sh; { echo 'pkill x'; } >> $S/gr5.sh; bash $S/gr5.sh")" "2:pkill-killall"
ok "GROUP ALLOW { echo harmless; } > f; bash f"             "$(run "{ echo 'echo hi'; } > $S/gr6.sh; bash $S/gr6.sh")" "0:-"
ok "GROUP ALLOW a group whose echo only quotes the word in a string" "$(run "{ echo 'echo \"pkill is banned\"'; } > $S/gr7.sh; bash $S/gr7.sh")" "0:-"

# mutation helper: apply OLD->NEW once to the hook, then none of the given deny fixtures may be denied any more (or, for ALLOW, all must now be denied)
mut() { # name old new mode(deny|allow) cmd...
  local name="$1" old="$2" new="$3" mode="$4"; shift 4
  local M="$T/mut-$name.sh"
  python3 -c 'import sys; s=open(sys.argv[1]).read(); open(sys.argv[2],"w").write(s.replace(sys.argv[3], sys.argv[4], 1))' "$HOOK" "$M" "$old" "$new"
  if cmp -s "$M" "$HOOK"; then ok "MUTATION [$name] the code it mutates exists" "no" "yes"; return; fi
  local total=0 hit=0 c
  for c in "$@"; do total=$((total+1)); [ "$(runh "$M" "$c" | cut -c1-1)" = "2" ] && hit=$((hit+1)); done
  if [ "$mode" = deny ]; then ok "MUTATION [$name] -> none of its $total fixtures is denied any more" "$hit" "0"
  else ok "MUTATION [$name] -> all $total allow fixtures would now be denied" "$hit" "$total"; fi
}
mut size-limit 'deny("script-file", "the script %s is larger' '(lambda *a: None)("script-file", "the script %s is larger' deny "bash $S/huge2.sh"
mut opt-value '[oO]", a):
            i += 2' '[oO]", a):
            i += 1' deny "bash -o pipefail $S/bad.sh" "bash -eo pipefail $S/bad.sh" "bash -euo pipefail $S/bad.sh" "bash +o noclobber $S/bad.sh" "bash -O extglob $S/bad.sh"
mut cd-tracking 'CWDS[-1] = resolve(tgt[0])' 'pass' deny "cd $S/sub && bash rel.sh" "pushd $S/sub; bash rel.sh" "(cd $S/sub; bash rel.sh)"
mut stdin-sources 'def stdin_scripts(seg, prev, depth):' 'def stdin_scripts(seg, prev, depth):
    return' deny "bash < $S/bad.sh" "bash -s < $S/bad.sh" "cat $S/bad.sh | bash" "bash <(cat $S/bad.sh)" "source <(cat $S/bad.sh)"
mut glob-star 'out.extend(sorted(glob.glob(resolve(w)))[:200])' 'pass' deny "bash $S/bad.s?" "bash $S/ba*.sh" "bash $S/b[a]d.sh"
mut glob-brace 'for alt in m.group(1).split(","):' 'for alt in []:' deny "bash $S/{good,bad}.sh"
mut copies 'add_write(resolve(ops[1]), [("src", resolve(ops[0]))], False)' 'pass' deny "cp $S/bad.sh $S/copy1.sh; bash $S/copy1.sh" "mv $S/mvsrc.sh $S/mvdst.sh; bash $S/mvdst.sh" "ln -s $S/bad.sh $S/link1.sh; bash $S/link1.sh"
mut syntax-only 'syntax_only = any(' 'syntax_only = False and any(' allow "bash -n $S/bad.sh" "sh -n $S/bad.sh" "bash -xn $S/bad.sh"
mut escapes 'def decode_escapes(t):' 'def decode_escapes(t):
    return t' deny "$CAN" "printf '\\160kill -f x' > $S/can5.sh; bash $S/can5.sh" "printf '\\x70kill -f x' > $S/can6.sh; bash $S/can6.sh" "echo -e '#!/bin/sh\\npkill -f x' > $S/can3.sh; sh $S/can3.sh"
mut copy-cat '        for t, ap in wts:
            add_write(t, items, ap)' '        pass' deny "cat $S/bad.sh > $S/d1.sh; bash $S/d1.sh" "cat $S/bad.sh >> $S/d1b.sh && bash $S/d1b.sh"
mut copy-tee 'add_write(resolve(x), items, "-a" in args)' 'pass' deny "tee $S/e1.sh < $S/bad.sh >/dev/null; bash $S/e1.sh" "cat $S/bad.sh | tee $S/e2.sh; bash $S/e2.sh"
mut copy-dd 'add_write(resolve(kv["of"]), [("src", resolve(kv["if"]))], False)' 'pass' deny "dd if=$S/bad.sh of=$S/d2.sh; bash $S/d2.sh"
mut copy-install '("cp", "mv", "ln", "install")' '("cp", "mv", "ln")' deny "install $S/bad.sh $S/d3.sh; bash $S/d3.sh"
mut rcfile-skip 'if a in ("--rcfile", "--init-file"):
            i += 2' 'if a in ("--rcfile", "--init-file"):
            i += 1' deny "bash --rcfile $S/good.sh $S/bad.sh"
mut rcfile-scan 'for f in expand_paths(args[k + 1]): scan_script(f, "shell", depth)' 'pass' deny "bash --rcfile $S/bad.sh -i" "bash --init-file $S/bad.sh -i"
mut busybox-applet 'if prog == "busybox" and args and base(args[0]) in SHELLS:' 'if False:' deny "busybox sh $S/bad.sh" "busybox ash $S/bad.sh"
mut heredoc-interp 'if any(danger_text(b_) for b_ in bodies):' 'if False:' deny "python3 - <<EOF
open('$S/h1.sh','w').write('pkill -f x')
EOF
bash $S/h1.sh" "node <<< \"require('child_process').execSync('pkill x')\""
mut append 'if append:
        WRITES.setdefault(path, []).extend(items)' 'if append:
        pass' deny "cp $S/good2.sh $S/ap1.sh && echo 'pkill -f x' >> $S/ap1.sh && bash $S/ap1.sh" "> $S/ap3.sh; echo 'pkill -f x' >> $S/ap3.sh; bash $S/ap3.sh" "echo 'echo a' >> $S/ap5.sh; echo 'pkill x' >> $S/ap5.sh; bash $S/ap5.sh"
mut install-options '("-m", "-o", "-g", "-S", "-t", "-T", "--mode", "--owner", "--group")' '()' deny "install -m 755 $S/bad.sh $S/in1.sh; bash $S/in1.sh" "install -o root -g wheel -m 0755 $S/bad.sh $S/in2.sh; bash $S/in2.sh"
mut dd-herestring 'add_write(resolve(kv["of"]), [("text", pay)] if pay.strip() else [("raw", None)], False)' 'pass' deny "dd of=$S/dd1.sh <<< 'pkill -f x'; bash $S/dd1.sh"
mut cat-all-sources 'items = [("src", resolve(a)) for a in args if not a.startswith("-")]
        pay' 'items = [("src", resolve(a)) for a in args[:1] if not a.startswith("-")]
        pay' deny "cat $S/good.sh $S/bad.sh > $S/ct1.sh; bash $S/ct1.sh"
mut env-s-words 'seg = words + seg[1:]' 'seg = seg[1:]' deny "cd $S && env -S 'bash -e' bad.sh" "cd $S && /usr/bin/env -S bash -e bad.sh" "cd $S && env -S 'bash -o pipefail' bad.sh"
mut payload-raw-scan 'judge("\n".join(texts), path, "autox" if kind == "auto" else kind, depth)' 'deny("script-file", "raw") if danger_text("\n".join(texts)) else None' allow "printf '#!/bin/bash\\n# do not pkill\\necho hi\\n' > $S/g1.sh; bash $S/g1.sh" "printf 'echo \"pkill is banned\"\\n' > $S/g2.sh; bash $S/g2.sh"
mut ansi-c 'elif c == "$" and i + 1 < n and s[i + 1] == "\x27":' 'elif False:' deny "echo \$'pkill x' > $S/an1.sh; bash $S/an1.sh" "printf \$'pkill x\\n' > $S/an2.sh; bash $S/an2.sh"
mut group-subshell-redirect 'if seg and re.match(r"[0-9]*>", seg[0]):' 'if False:' deny "(echo 'pkill x') > $S/gr4.sh; bash $S/gr4.sh"
mut group-brace-redirect 'gp = groups.pop() if groups else []
            for t, ap in redirect_write_targets(seg):' 'gp = groups.pop() if groups else []
            for t, ap in []:' deny "{ echo 'pkill x'; } > $S/gr1.sh; bash $S/gr1.sh" "{ echo 'killall x'; } > $S/gr2.sh; sh $S/gr2.sh" "{ echo '#!/bin/bash'; echo 'pkill -f x'; } > $S/gr3.sh; bash $S/gr3.sh"
mut shell-list ', "ash", "mksh", "tcsh", "csh", "rbash")' ')' deny "tcsh $S/bad.sh" "csh $S/bad.sh" "rbash $S/bad.sh" "ash $S/bad.sh" "mksh $S/bad.sh"

ok "SAME-CMD ALLOW write a harmless script and run it"                "$(run "printf 'echo hi\\n' > $S/new6.sh; bash $S/new6.sh")" "0:-"
# mutation of the file scanner: with scan_script disabled none of the file/same-command fixtures is denied
M="$T/mut-scan.sh"; sed '/^def scan_script(path, kind, depth):/a\
    return' "$HOOK" > "$M"
if cmp -s "$M" "$HOOK"; then ok "MUTATION [script-scan] the function exists in the hook" "no" "yes"; else
  total=0; still=0
  for cmd in "bash $S/bad.sh" "source $S/bad.sh" "$S/bad.sh" "python3 $S/bad.py" "node $S/bad.js" "bash $S/outer.sh" "printf 'pkill -f x\\n' > $S/new1.sh; bash $S/new1.sh" "$S/bad-shebang"; do
    total=$((total+1)); [ "$(runh "$M" "$cmd" | cut -c1-1)" = "2" ] && still=$((still+1))
  done
  ok "MUTATION [script-scan] scan_script disabled -> none of its $total file fixtures is denied any more" "$still" "0"
fi
M="$T/mut-sc.sh"; sed 's/deny("script-file"/(lambda *a: None)("script-file"/' "$HOOK" > "$M"
total=0; still=0
for cmd in "python3 $S/bad.py" "node $S/bad.js" "printf 'import os; os.system(\\"pkill x\\")' > $S/new5.py; python3 $S/new5.py" "$S/bad-shebang" "python3 $S/bad2.py"; do
  total=$((total+1)); [ "$(runh "$M" "$cmd")" = "2:script-file" ] && still=$((still+1))
done
ok "MUTATION [script-file] disabled -> none of its $total fixtures carries that rule any more" "$still" "0"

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
