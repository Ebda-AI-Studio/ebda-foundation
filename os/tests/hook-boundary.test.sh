#!/usr/bin/env bash
# Hook-boundary probes (canon D01-002): every PreToolUse hook in os/ops/hooks/ is fed a payload for the action it protects and must DENY it (exit 2),
# plus one legal near-miss that must pass (a guard that trips on legal work gets switched off). Pure payload -> exit code; nothing is installed.
# A new hook file in os/ops/hooks/ that is neither probed here nor listed in NOT_PRETOOLUSE fails the "every hook is probed" check.
# Usage: bash os/tests/hook-boundary.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
H="$ROOT/os/ops/hooks"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# payload <tool> <key> <value> [extra-json-object]  -> PreToolUse JSON
payload() { jq -cn --arg t "$1" --arg k "$2" --arg v "$3" --argjson x "${4:-{\}}" '{tool_name:$t, tool_input:{($k):$v}} + $x'; }
bash_p() { payload Bash command "$1" "${2:-{\}}"; }
# deny <hook> <label> <payload> / allow <hook> <label> <payload>
run() { printf '%s' "$3" | bash "$H/$1.sh" >/dev/null 2>&1; echo $?; }
deny()  { [ "$(run "$1" "$2" "$3")" = 2 ] && ok "$1 DENIES $2" || no "$1 did not deny $2"; PROBED="$PROBED $1"; }
allow() { [ "$(run "$1" "$2" "$3")" = 0 ] && ok "$1 allows $2" || no "$1 wrongly blocked $2"; }
PROBED=""

# block-no-verify: git invocations that route around hooks
deny  block-no-verify "git commit --no-verify" "$(bash_p 'git commit --no-verify -m x')"
deny  block-no-verify "git push --no-verify" "$(bash_p 'git push --no-verify origin main')"
allow block-no-verify "a commit message that mentions the flag" "$(bash_p 'git commit -m "never use --no-verify"')"

# block-git-add-all
deny  block-git-add-all "git add -A" "$(bash_p 'git add -A')"
deny  block-git-add-all "git add ." "$(bash_p 'git add .')"
allow block-git-add-all "git add ./src/file.ts" "$(bash_p 'git add ./src/file.ts')"

# block-stash-pop
deny  block-stash-pop "git stash pop" "$(bash_p 'git stash pop')"
deny  block-stash-pop "bare git stash" "$(bash_p 'git stash')"
allow block-stash-pop "git stash push -m tag" "$(bash_p 'git stash push -m tag')"

# block-pkill-pattern
deny  block-pkill-pattern "pkill -f" "$(bash_p 'pkill -f vitest')"
deny  block-pkill-pattern "killall" "$(bash_p 'killall node')"
deny  block-pkill-pattern "flock ... git push" "$(bash_p 'flock /tmp/x git push origin b')"
deny  block-pkill-pattern "kill of a substitution" "$(bash_p 'kill $(pgrep node)')"
deny  block-pkill-pattern "pgrep | xargs kill" "$(bash_p 'pgrep node | xargs kill')"
deny  block-pkill-pattern "kill -9 -1" "$(bash_p 'kill -9 -1')"
allow block-pkill-pattern "kill <pid>" "$(bash_p 'kill 12345')"

# protect-config: an EXISTING gate config
echo '{}' > "$T/tsconfig.json"
deny  protect-config "editing an existing tsconfig.json" "$(payload Edit file_path "$T/tsconfig.json")"
deny  protect-config "writing over an existing .gitignore" "$(touch "$T/.gitignore"; payload Write file_path "$T/.gitignore")"
allow protect-config "creating a config that does not exist yet" "$(payload Write file_path "$T/eslint.config.js")"
allow protect-config "editing an ordinary source file" "$(payload Edit file_path "$T/index.ts")"

# block-handoff-clobber: another session's handoff; a subagent on the controller's file
A=11111111-1111-1111-1111-111111111111; B=22222222-2222-2222-2222-222222222222
deny  block-handoff-clobber "writing another session's handoff" "$(payload Write file_path "/r/.handoff/$B.md" "{\"session_id\":\"$A\"}")"
deny  block-handoff-clobber "a subagent writing the bare controller handoff" "$(payload Write file_path "/r/.handoff/$A.md" "{\"session_id\":\"$A\",\"agent_id\":\"a1\"}")"
allow block-handoff-clobber "own handoff" "$(payload Write file_path "/r/.handoff/$A.md" "{\"session_id\":\"$A\"}")"
allow block-handoff-clobber "a subagent's <session>-<role>.md" "$(payload Write file_path "/r/.handoff/$A-migration.md" "{\"session_id\":\"$A\",\"agent_id\":\"a1\"}")"

# deny-agent-on-usage-stop: no new subagents while the fan-out stop file exists
export USAGE_STATE="$T/usage"; mkdir -p "$USAGE_STATE"
allow deny-agent-on-usage-stop "an Agent call with no stop file" "$(payload Agent prompt x)"
echo "weekly 91%" > "$USAGE_STATE/fanout-stop"
deny  deny-agent-on-usage-stop "an Agent call while the stop file exists" "$(payload Agent prompt x)"
deny  deny-agent-on-usage-stop "a Task call while the stop file exists" "$(payload Task prompt x)"
allow deny-agent-on-usage-stop "a Bash call while the stop file exists" "$(bash_p 'ls')"

# block-root-checkout-commit: a commit in a main checkout (a real throwaway repo)
R="$T/repo"; git init -q -b main "$R" && git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$R" worktree add -q -b feat/x "$T/wt" >/dev/null 2>&1
deny  block-root-checkout-commit "git commit in the main checkout on main" "$(bash_p 'git commit -m x' "{\"cwd\":\"$R\"}")"
deny  block-root-checkout-commit "cd <root> && git commit" "$(bash_p "cd $R && git commit -m x")"
allow block-root-checkout-commit "git commit in a linked worktree" "$(bash_p 'git commit -m x' "{\"cwd\":\"$T/wt\"}")"

# block-worktree-install: a per-worktree install while a dependency cache exists (cache probe stubbed: --check exits 0 = hit, 1 = miss)
printf '#!/usr/bin/env bash\n[ "${1:-}" = --check ] && exit "${STUB_CACHE_MISS:-0}"; exit 0\n' > "$T/wt-deps-stub.sh"
export WT_DEPS_BIN="$T/wt-deps-stub.sh"
deny  block-worktree-install "npm ci in a linked worktree with a cache hit" "$(bash_p 'npm ci' "{\"cwd\":\"$T/wt\"}")"
deny  block-worktree-install "pnpm install in a linked worktree with a cache hit" "$(bash_p 'pnpm install' "{\"cwd\":\"$T/wt\"}")"
allow block-worktree-install "npm install <pkg> (a genuine lockfile change)" "$(bash_p 'npm install left-pad' "{\"cwd\":\"$T/wt\"}")"
allow block-worktree-install "WT_ALLOW_INSTALL=1 npm ci" "$(bash_p 'WT_ALLOW_INSTALL=1 npm ci' "{\"cwd\":\"$T/wt\"}")"
allow block-worktree-install "npm ci in the main checkout" "$(bash_p 'npm ci' "{\"cwd\":\"$R\"}")"
[ "$(STUB_CACHE_MISS=1 run block-worktree-install miss "$(bash_p 'npm ci' "{\"cwd\":\"$T/wt\"}")")" = 0 ] && ok "block-worktree-install allows npm ci on a cache MISS" || no "block-worktree-install blocked npm ci on a cache miss"

# action-table (money out / refunds / irreversible sends are parked, never run; fails closed)
export ACTION_TABLE_QUEUE="$T/approvals-queue.md" ACTION_TABLE_DIR="$T/action-table-dir"
deny  action-table "stripe refunds create" "$(bash_p 'stripe refunds create --charge ch_1')"
deny  action-table "a piped shell (code from a pipe)" "$(bash_p 'echo x | sh')"
allow action-table "git status" "$(bash_p 'git status')"

# protect-global-rules (opt-in): generated rule copies are never edited by hand (full cases: os/ops/tests/protect-global-rules.test.sh)
deny  protect-global-rules "an edit to the generated home AGENTS.md" "$(payload Write file_path "$HOME/AGENTS.md")"
allow protect-global-rules "an edit to a repo's own AGENTS.md" "$(payload Write file_path "$T/repo/AGENTS.md")"

# warn-agent-no-model is advisory by design: it must WARN (stdout message) and still exit 0
out="$(payload Agent prompt x | bash "$H/warn-agent-no-model.sh" 2>&1)"; rc=$?
{ [ "$rc" = 0 ] && grep -q "subagent without model" <<<"$out"; } && ok "warn-agent-no-model warns on an Agent call with no model (exit 0)" || no "warn-agent-no-model did not warn (rc=$rc)"
out="$(payload Agent model sonnet | bash "$H/warn-agent-no-model.sh" 2>&1)"
[ -z "$out" ] && ok "warn-agent-no-model is silent when the model is set" || no "warn-agent-no-model warned despite a model: $out"
PROBED="$PROBED warn-agent-no-model"

# every hook file in os/ops/hooks/ is probed above, or is declared non-PreToolUse here
NOT_PRETOOLUSE="post-merge-auto-cleanup post-worktree-deps"
for hf in "$H"/*.sh; do
  n="$(basename "$hf" .sh)"
  case " $PROBED $NOT_PRETOOLUSE " in *" $n "*) ok "hook $n is covered" ;; *) no "hook $n has no boundary probe (add one, or list it in NOT_PRETOOLUSE if it is not a PreToolUse guard)" ;; esac
done
for n in $NOT_PRETOOLUSE; do
  grep -q "claude-hook: PreToolUse" "$H/$n.sh" && no "$n is listed NOT_PRETOOLUSE but declares PreToolUse" || ok "$n really is not a PreToolUse hook"
done
echo "hook-boundary: $p passed, $f failed"
[ "$f" -eq 0 ]
