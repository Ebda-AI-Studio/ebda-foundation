#!/usr/bin/env bash
# pr-overlap.sh with a stubbed gh. Run: bash os/ops/tests/pr-overlap.test.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 - got '$2' want '$3'"; fail=$((fail+1)); fi; }
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1; unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
printf '#!/bin/sh\ncat "%s/answer.json"\n' "$T" > "$T/gh"; chmod +x "$T/gh"
export GH_BIN="$T/gh"
pr() { printf '{"number":%s,"headRefName":"%s","mergeQueueEntry":%s,"files":{"pageInfo":{"hasNextPage":%s},"nodes":[{"path":"%s"}]}}' "$1" "$2" "$3" "$4" "$5"; }
page() { printf '{"data":{"repository":{"pullRequests":{"pageInfo":{"hasNextPage":false},"nodes":[%s]}}}}\n' "$1" > "$T/answer.json"; }

page "$(pr 7 fix/a null false src/a.ts),$(pr 9 fix/b '{"position":1}' false src/a.ts),$(pr 8 fix/c null false src/z.ts)"
out="$(bash "$HERE/pr-overlap.sh" --repo o/r src/a.ts 2>&1)"; rc=$?
ok "two PRs share the file: exit 1" "$rc" 1
ok "the queued PR is named first" "$(head -1 <<< "$out")" "overlap: #9 (IN THE MERGE QUEUE) also changes src/a.ts"
ok "the unrelated PR is not named" "$(grep -c '#8' <<< "$out")" 0
ok "no shared file: exit 0" "$(bash "$HERE/pr-overlap.sh" --repo o/r src/new.ts >/dev/null 2>&1; echo $?)" 0

git init -q -b main "$T/r"; cd "$T/r" || exit 1
git config user.email t@example.invalid; git config user.name t
echo a > a; git add a; git commit -qm init; git update-ref refs/remotes/origin/main HEAD
git checkout -qb fix/mine; mkdir src; echo x > src/a.ts; git add src; git commit -qm change
page "$(pr 7 fix/mine null false src/a.ts)"
ok "the branch's own PR is not an overlap" "$(bash "$HERE/pr-overlap.sh" --repo o/r --branch >/dev/null 2>&1; echo $?)" 0
page "$(pr 7 fix/other null false src/a.ts)"
ok "--branch compares the files the branch changed" "$(bash "$HERE/pr-overlap.sh" --repo o/r --branch >/dev/null 2>&1; echo $?)" 1

page "$(pr 7 fix/a null true src/q.ts)"
ok "a PR with a cut file list is not 'no overlap'" "$(bash "$HERE/pr-overlap.sh" --repo o/r src/a.ts >/dev/null 2>&1; echo $?)" 2
printf '#!/bin/sh\nexit 1\n' > "$T/gh"
ok "GitHub not answering is 'not known', never 'no overlap'" "$(bash "$HERE/pr-overlap.sh" --repo o/r src/a.ts >/dev/null 2>&1; echo $?)" 2
ok "no GitHub remote: not known" "$(bash "$HERE/pr-overlap.sh" src/a.ts >/dev/null 2>&1; echo $?)" 2
ok "the shared copy is the same file as the installed one" "$(cmp -s "$HERE/pr-overlap.sh" "$HERE/../../ops/pr-overlap.sh" && echo same || echo differs)" same
echo "---"; echo "pr-overlap: $pass passed, $fail failed"; [ "$fail" = 0 ]
