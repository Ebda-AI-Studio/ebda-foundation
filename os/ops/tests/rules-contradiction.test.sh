#!/usr/bin/env bash
# rules-contradiction-check.py: the lines under MUST have to fire (most are sanitized real past conflicts; the ask lines and a few
# merge/stamp lines are written for the test), the lines under CLEAN have to stay silent (most are real text). Low false positives matter more than recall, so a new false alarm gets a line here before the pattern changes.
# Also proven: the values come from the source file (change it and the verdicts flip), the allow marker needs a reason, generated
# text is skipped, and a value that disappears from the source is an error, not a pass.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1; C="$(pwd)/rules-contradiction-check.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
H="$T/home"; mkdir -p "$H/.claude"
_pass=0; _fail=0
ok() { echo "PASS: $1"; _pass=$((_pass+1)); }
no() { echo "FAIL: $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; _fail=$((_fail+1)); }

# source <builders> <verifiers> <prs> <runner sentence> <stamp sentence>
source_file() {
  cat > "$H/.claude/CLAUDE.md" <<EOF
# rules
- **CI:** Studio $4 (free, public).
- **Shared-resource safety:** merge ONLY via \`ops/merge-gate.sh\`.
- A moved head is re-reviewed; $5
<!-- POLICY:BEGIN -->
ask.money=ahmad
ask.design=ahmad
ask.legal=ahmad
ask.irreversible=ahmad
ask.other=default
ask.pr-cap=default       # CAP-OFF-1
team.builders=$1      # NO-LIMITS-1
team.verifiers=$2     # NO-LIMITS-1
pr.softcap=$3         # NO-LIMITS-1
<!-- POLICY:END -->
EOF
}
now() { source_file nocap nocap nocap "CI runs on GitHub-hosted runners" "stamp carrying is OFF until the fix is merged."; }
run() { out=$(RCC_HOME="$H" OS_PROJECTS_DIR="${P:-}" OS_ORG="${ORG:-}" OS_HOME="${F:-}" python3 -I "$C" "$@" 2>&1); rc=$?; }
now

# ---- must fire: <rule>|<line>
n=0
while IFS= read -r l; do
  [ -n "$l" ] || continue
  rule="${l%%|*}"; printf '%s\n' "${l#*|}" > "$T/must.md"; n=$((n+1))
  run --files "$T/must.md"
  { [ "$rc" = 1 ] && grep -qF "CONFLICT [$rule] $T/must.md:1:" <<<"$out"; } || no "must fire [$rule]: ${l#*|}" "$out"
done <<'MUST'
pr-cap|      - Soft cap: 25 open PRs per repo.
pr-cap|7. [M05] One PR per theme; soft cap 25 open PRs per repo (GROUPS-1222); up to 6 builders while host load < ~15.
builder-cap|7. [M05] One PR per theme; soft cap 25 open PRs per repo (GROUPS-1222); up to 6 builders while host load < ~15.
builder-cap|- **Builders** (Sonnet, up to 6 while the host load stays under ~15):
builder-cap|Keep LEAN mode while doing it: max 2 agents, Sonnet, reports ≤10 lines.
builder-cap|- fixer.sh (deduped, max 2 concurrent Sonnet fixers) wired into the watcher.
builder-cap|- [team-shape](team.md) - **3 builders + 2 verifiers (browser + evidence), group PRs, CI-first chain**
verifier-cap|- [team-shape](team.md) - **3 builders + 2 verifiers (browser + evidence), group PRs, CI-first chain**
verifier-cap|- code runs out before checks do: run 2 verifiers (1 browser, the only one; 1 evidence).
verifier-cap|1. When rows lack a live check rather than code, run two verifiers: one browser and one evidence-only.
verifier-cap|    - 1 browser verifier (the only one); evidence verifiers prove merged rows on the live site, read-only.
verifier-cap|review parallel with CI, 1 chain/PR, land before launching, 2 verifiers, design after 2 rounds
pr-cap|Open PRs are capped to what the runners can test (2 runners -> keep ≤10 open PRs).
pr-cap|a watcher starts a fixer on the FIRST failed check; cap open PRs to what the runners can test
pr-cap|3b. Open-PR cap (CAP-P1-1216): 20 non-draft; `WT_PRIORITY=p1` never waits.
pr-cap|5. Land before launching more (open-PR cap 15); group PRs.
pr-cap|new PRs only for money/auth or a new theme, soft cap 25; fold drafts by cherry-pick
merge-route|Admin merge (`gh pr merge --admin --match-head-commit`) only when the owner asks.
merge-route|- an offline runner may be admin-merged, but ONLY with explicit human OK
merge-route|gh pr merge 12 --squash --delete-branch
merge-route|3. When green, run `gh pr merge --squash`.
runners|description: never use GitHub-hosted runners (paid minutes); all CI on the Mac self-hosted runners
runners|Never run CI on GitHub-hosted runners in any of his orgs.
ask|Refunds under 100 can go out without asking.
ask|Deletes are fine, no need to ask.
ask|Always ask Ahmad before every merge.
stamp-carry|  - A stamp carries over to a new head that touches no money/auth/migration path.
stamp-carry|Rebased heads: carry the stamp to the new sha.
MUST
printf 'Refunds can go out without asking.\n' > "$T/must.md"; run --files "$T/must.md"
grep -q 'breaks .*"ask.money=ahmad' <<<"$out" && ok "an ask conflict quotes the line of its own class" || no "ask line" "$out"
[ "$_fail" = 0 ] && ok "all $n conflict lines fire, each with its rule, file and line"

# ---- must stay silent
cat > "$T/clean.md" <<'CLEAN'
## Final status: 21 PRs shipped, 0 open PRs, 5 parallel Sonnet agents did the port.
- 3 builders, a reviewer and a browser verifier all ran suites locally; the Mac hung at load 35.
- On that day the controller ran 6 builders (some only fixing reds), 2 verifiers and the reviewer looping on new heads.
- 24 open PRs on 2 runners, 34 queued runs; three PRs then failed CI on formatting.
- **ETA** = open PRs ÷ 5 × median queue run, plus the red fixes.
- **Batched queue:** the merge queue builds and merges up to 5 PRs per run (min 3, max 5, wait 5 min).
- the controller reported "26 open PRs vs cap 15" although the cap had been lifted that day
- no open-PR cap: `OS_OPEN_PR_CAP=1000` for the worktree script
- the index is over the soft cap and 1.4KB from the 24.4KB hard limit; soft cap 24 KB of PR notes
### 1. Daily PR cap for the auto-fix daemon
- Signed-in Chrome: at most one agent in the browser at a time.
- Never >1-2 concurrent `claude -p` workers; max 2 concurrent `claude -p` agents.
- dispatch one Sonnet agent per course folder (49 courses, ~14 concurrent)
- Up to 6 builders was the old limit (superseded); see the source.
- limits: up to 6 builders, now NO-LIMITS-1
- Merges go ONLY through the merge gate (never `gh pr merge` directly).
- **`gh pr merge --admin` bypasses the base-branch policy but NOT "All comments must be resolved"**
- `gh pr merge --rebase` and `--squash` give main NEW shas.
- Never admin-merge past a failing security check.
- NEVER GitHub-hosted runners on PRIVATE repos
- Self-hosted runner groups disallow public repos.
- Never send money or a refund without asking.
- Ask Ahmad before any refund.
- Ask Ahmad only about money, design, legal or irreversible things; otherwise take the default.
- Stamps do not carry to a new head. A stamp never carries over.
- `stamp-carry.sh` is installed but stamp carrying is OFF.
- retro lessons (flake quarantine; stamp carry-over; one status line) live in the source file
- A dead fleet blocks ALL CI: every repo is `runs-on: self-hosted`, so PRs sit with blank checks.
- the ruleset has an admin bypass; an admin merge is `gh pr merge <n> --admin --match-head-commit <sha>`
- on the QA store: settings, products, refunds on test orders are allowed without asking
1. Do not ask further product/design questions. The user already has a project.
CLEAN
run --files "$T/clean.md"
{ [ "$rc" = 0 ] && ! grep -q CONFLICT <<<"$out"; } && ok "real clean text raises nothing (exit 0)" || no "false positive on clean text (rc=$rc)" "$out"

# ---- the values are read from the source, not typed in the script
printf 'up to 6 builders at once; run 2 verifiers; soft cap: 25 open PRs\n' > "$T/v.md"
source_file 6 2 25 "CI runs on GitHub-hosted runners" "stamp carrying is OFF."
run --files "$T/v.md"; [ "$rc" = 0 ] && ok "the same line agrees when the source says 6 / 2 / 25" || no "agreeing values were flagged" "$out"
source_file 4 2 25 "CI runs on GitHub-hosted runners" "stamp carrying is OFF."
run --files "$T/v.md"
{ [ "$rc" = 1 ] && [ "$(grep -c CONFLICT <<<"$out")" = 1 ] && grep -q 'builder-cap.*breaks .*CLAUDE.md:[0-9]*: "team.builders=4' <<<"$out"; } \
  && ok "changing one value in the source flags only that rule and quotes its line" || no "source change did not flip one verdict" "$out"
source_file nocap nocap nocap "CI runs on self-hosted runners" "a stamp carries over to a safe head."
printf 'CI runs on free GitHub-hosted runners.\nStamps never carry to a new head.\n' > "$T/v.md"
run --files "$T/v.md"
{ grep -q 'CONFLICT \[runners\]' <<<"$out" && grep -q 'CONFLICT \[stamp-carry\]' <<<"$out"; } && ok "runner and stamp rules follow the source in the other direction" || no "reverse direction" "$out"
now

# ---- the source must agree with itself
printf '%s\n' '7. One PR per theme; soft cap 25 open PRs per repo.' >> "$H/.claude/CLAUDE.md"
run; { [ "$rc" = 1 ] && grep -q 'CONFLICT \[pr-cap\] ~/.claude/CLAUDE.md' <<<"$out"; } && ok "a source that contradicts its own policy block is reported" || no "self-contradiction" "$out"
now

# ---- allow marker
printf '%s\n' '<!-- rules-allow merge-route: owner asked for it on this repo, DEC-7 -->' 'Admin merge (`gh pr merge --admin`) only when he asks.' > "$T/a.md"
run --files "$T/a.md"; { [ "$rc" = 0 ] && grep -q 'ALLOWED  \[merge-route\]' <<<"$out"; } && ok "a marker with a reason allows the line and still lists it" || no "allow marker" "$out"
printf '%s\n' 'Soft cap: 25 open PRs per repo. <!-- rules-allow pr-cap: only two runners on this repo -->' > "$T/a.md"
run --files "$T/a.md"; [ "$rc" = 0 ] && ok "a marker on the same line works" || no "same-line marker" "$out"
printf '%s\n' 'Soft cap: 25 open PRs per repo. <!-- rules-allow pr-cap: -->' > "$T/a.md"
run --files "$T/a.md"; { [ "$rc" = 1 ] && grep -q 'marker has no reason' <<<"$out"; } && ok "a marker without a reason does not count" || no "empty reason accepted" "$out"
printf '%s\n' 'Soft cap: 25 open PRs per repo. <!-- rules-allow builder-cap: a reason for another rule -->' > "$T/a.md"
run --files "$T/a.md"; [ "$rc" = 1 ] && ok "a marker for another rule does not count" || no "wrong-rule marker accepted" "$out"

# ---- what the default scan reads and skips
P="$T/my projects"; ORG="Main-Org"
bad='Soft cap: 25 open PRs per repo.'
mkdir -p "$P/Main-Org/app" "$P/Other/app" "$P/_worktrees/x" "$P/Main-Org/app/node_modules/y" "$H/.hermes" "$H/.claude/projects/-h/memory/_scoped" \
  "$H/.claude/skills/s" "$H/.claude/agents" "$H/.claude/commands"
printf '%s\n' "$bad" 'All CI on self-hosted runners.' > "$P/Main-Org/app/CLAUDE.md"
printf '%s\n' '# other' 'All CI on self-hosted runners.' > "$P/Other/app/AGENTS.md"
printf '%s w\n' "$bad" > "$P/_worktrees/x/CLAUDE.md"; printf '%s n\n' "$bad" > "$P/Main-Org/app/node_modules/y/CLAUDE.md"
printf '%s\n' 'persona' '<!-- ONE-WAY:BEGIN x -->' "$bad" '<!-- ONE-WAY:END -->' 'Run 2 verifiers.' > "$H/.hermes/SOUL.md"
printf '%s f\n' "$bad" > "$H/.claude/projects/-h/memory/feedback-x.md"
printf '%s i\n' "$bad" > "$H/.claude/projects/-h/memory/MEMORY-ci.md"
printf '%s p\n' "$bad" > "$H/.claude/projects/-h/memory/project-x.md"
printf '%s s\n' "$bad" > "$H/.claude/projects/-h/memory/_scoped/feedback-y.md"
printf '%s k\n' "$bad" > "$H/.claude/skills/s/SKILL.md"
printf '%s a\n' "$bad" > "$H/.claude/agents/a.md"
printf '%s c\n' "$bad" > "$H/.claude/commands/c.md"
run
for want in '\[pr-cap\] .*Main-Org/app/CLAUDE.md:1' '\[runners\] .*Main-Org/app/CLAUDE.md:2' '\[verifier-cap\] ~/.hermes/SOUL.md:5' 'memory/feedback-x.md:1' \
  'memory/MEMORY-ci.md:1' 'skills/s/SKILL.md:1' 'agents/a.md:1' 'commands/c.md:1'; do
  grep -q "CONFLICT .*$want" <<<"$out" && ok "scans $want" || no "missed $want" "$out"
done
for skip in _worktrees node_modules _scoped 'SOUL.md:3' 'Other/app' 'project-x.md'; do
  grep -q "CONFLICT .*$skip" <<<"$out" && no "should skip $skip" "$out" || ok "skips $skip"
done
P=""; ORG=""

# ---- script defaults: a cap left in a config file holds although every text file is right (a leftover 15 in the user's os.env, 2026-12-22)
F="$T/fdn"; mkdir -p "$F/os/config" "$F/os/ops/lib"; now
rm -rf "$H/.hermes" "$H/.claude/projects" "$H/.claude/skills" "$H/.claude/agents" "$H/.claude/commands"
defaults() {  # <number>, written the way each real file spells it
  printf 'OS_OPEN_PR_CAP="${OS_OPEN_PR_CAP:-%s}" # NO-LIMITS-1\nOS_MAX_BUILDERS="${OS_MAX_BUILDERS:-2}"\n' "$1" > "$H/.claude/os.env"
  printf '# foundation copy\nOS_OPEN_PR_CAP="${OS_OPEN_PR_CAP:-%s}"\n' "$1" > "$F/os/config/os.env"
  printf '  : "${OS_OPEN_PR_CAP:=%s}"\n' "$1" > "$F/os/ops/lib/os-config.sh"
  printf 'CAP="${OS_OPEN_PR_CAP:-%s}"\n' "$1" > "$F/os/ops/new-task-worktree.sh"
}
defaults 15; printf -- '- id: M05\n  rule: Open-PR cap 20 non-draft PRs per repo, max 2 builders\n' > "$F/rules.yaml"; run
for want in '\.claude/os.env:1' 'os/config/os.env:2' 'os-config.sh:1' 'new-task-worktree.sh:1' 'rules.yaml:2'; do
  grep -q "CONFLICT \[pr-cap\] .*$want" <<<"$out" && ok "reads the default in $want" || no "missed the default in $want" "$out"
done
defaults 1000; printf -- '- id: M05\n  rule: One PR per theme; no cap on open PRs or agents\n' > "$F/rules.yaml"; run
[ "$rc" = 0 ] && ok "1000 (no cap) and the drain's re-run limit are silent" || no "clean defaults flagged (rc=$rc)" "$out"
F=""

# ---- cannot check is not a pass
grep -v 'team.verifiers' "$H/.claude/CLAUDE.md" > "$T/s" && cp "$T/s" "$H/.claude/CLAUDE.md"
printf 'nothing here\n' > "$T/v.md"
run --files "$T/v.md"; { [ "$rc" = 2 ] && grep -q 'LOST     team.verifiers' <<<"$out"; } && ok "a value gone from the source exits 2 and names it" || no "lost value (rc=$rc)" "$out"
sed 's/^def scan(/def scan_gone(/' "$C" > "$T/broken.py"; out=$(RCC_HOME="$H" python3 -I "$T/broken.py" --files "$T/v.md" 2>&1); rc=$?
[ "$rc" = 2 ] && ok "a scanner that crashes exits 2, not 1 (= conflicts)" || no "crash (rc=$rc)" "$out"
rm "$H/.claude/CLAUDE.md"; run --files "$T/v.md"; [ "$rc" = 2 ] && ok "a missing source exits 2" || no "missing source (rc=$rc)" "$out"

echo "rules-contradiction: $_pass passed, $_fail failed"
[ "$_fail" = 0 ]
