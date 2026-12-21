#!/usr/bin/env bash
# Constitution M05: new-task-worktree.sh refuses a new worktree when the repo has more open PRs than OS_OPEN_PR_CAP (NON-DRAFT PRs; WT_PRIORITY=p1 passes, CAP-P1-1216).
# The default is no cap (1000, os/config/os.env; PR-CAP-OFF-1221, NO-CAPS-1222); the refusal cases below set a cap of 20 themselves.
# Runs against a stub gh and a throwaway repo; nothing touches GitHub. Usage: bash os/tests/open-pr-cap.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NTW="$ROOT/os/ops/new-task-worktree.sh"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/bin" "$T/proj/Biz/internal-projects/widget"
git -C "$T/proj/Biz/internal-projects/widget" init -q
mkdir -p "$T/Acme/widget"; git -C "$T/Acme/widget" init -q --bare
git -C "$T/proj/Biz/internal-projects/widget" remote add origin "file://$T/Acme/widget"
# stub gh: `pr list` prints $OPEN_N (the --jq length result); GH_FAIL=1 = unreadable GitHub
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
[ -n "${GH_FAIL:-}" ] && exit 1
if [ "$1 $2" = "pr list" ]; then
  case " $* " in *" --head "*) [ -n "${HEAD_FAIL:-}" ] && exit 1; echo "${HEAD_PR:-}"; exit 0 ;; esac
  echo "$*" > "$T/gh.args"; echo "${OPEN_N:-0}"; exit 0
fi
exit 1
STUB
chmod +x "$T/bin/gh"
run() { env -i HOME="$T/home" PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" T="$T" OS_PROJECTS_DIR="$T/proj" PROJECTS_ROOT="$T/proj" OS_WORKTREE_ROOT="$T/wt" \
  WT_MIN_FREE_GB=0 WT_SKIP_DEPS=1 EBDA_OS_LOCAL_ENV="$T/none.env" ${CAPSET-OS_OPEN_PR_CAP=20} "$@" bash "$NTW" widget "${BR:-feat/x}" 2>&1; }

CAPSET=""; out="$(run OPEN_N=200)"; rc=$?; unset CAPSET
[ "$rc" != 4 ] && ! grep -q "above the cap" <<<"$out" && ok "no cap by default: 200 open PRs are not refused (NO-CAPS-1222)" || no "the default still caps open PRs (rc=$rc): $out"
out="$(OPEN_N=21 run OPEN_N=21)"; rc=$?
[ "$rc" = 4 ] && grep -q "21 open PRs, above the cap of 20" <<<"$out" && ok "21 open PRs: refused (exit 4), message names the cap" || no "21 open not refused (rc=$rc): $out"
grep -q -- "--repo Acme/widget" "$T/gh.args" && grep -q -- "--state open" "$T/gh.args" && ok "counts gh pr list --state open for the target repo" || no "wrong gh args: $(cat "$T/gh.args" 2>/dev/null)"
out="$(run OPEN_N=20)"; rc=$?
[ "$rc" != 4 ] && ! grep -q "above the cap" <<<"$out" && ok "20 open PRs (at the cap): not refused by the cap" || no "20 refused (rc=$rc)"
out="$(run OPEN_N=5 OS_OPEN_PR_CAP=3)"; rc=$?
[ "$rc" = 4 ] && grep -q "above the cap of 3" <<<"$out" && ok "OS_OPEN_PR_CAP overrides the cap" || no "override ignored (rc=$rc)"
out="$(run OPEN_N=40 WT_FORCE=1)"; rc=$?
[ "$rc" != 4 ] && ok "WT_FORCE=1 overrides" || no "WT_FORCE ignored"
out="$(run GH_FAIL=1)"; rc=$?
[ "$rc" != 4 ] && ! grep -q "above the cap" <<<"$out" && ok "unreadable GitHub does not block (WIP limit, not a safety gate)" || no "GH failure blocked (rc=$rc)"
# PR-CAP-EXISTING-1: above the cap, a branch that already has an open PR is allowed; a new branch / failed lookup is refused.
out="$(run OPEN_N=21)"; rc=$?
[ "$rc" = 4 ] && grep -q "above the cap of 20" <<<"$out" && ok "above cap + new branch (no open PR): still refused (exit 4)" || no "new branch over cap not refused (rc=$rc)"
out="$(run OPEN_N=21 HEAD_PR=77)"; rc=$?
[ "$rc" != 4 ] && ! grep -q "REFUSING" <<<"$out" && grep -q "PR #77 " <<<"$out" && ok "above cap + branch with open PR #77: allowed, says why" || no "existing-PR branch refused/unannounced (rc=$rc): $out"
out="$(run OPEN_N=21 HEAD_FAIL=1)"; rc=$?
[ "$rc" = 4 ] && grep -q "above the cap of 20" <<<"$out" && ok "above cap + head lookup error: refused (exit 4)" || no "lookup error not refused (rc=$rc)"
# remote-only PR branch: the allowed worktree must be that branch (HEAD == origin sha, no start commit), not a new branch off main
W="$T/proj/Biz/internal-projects/widget"
git -C "$T/Acme/widget" symbolic-ref HEAD refs/heads/main  # CI git defaults to master: without a main HEAD the script cannot resolve the default branch
git -C "$W" checkout -q -b main; git -C "$W" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base; git -C "$W" push -q origin main
git -C "$W" checkout -q -b feat/pr1; git -C "$W" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "pr work"; git -C "$W" push -q origin feat/pr1
PRSHA="$(git -C "$W" rev-parse HEAD)"; git -C "$W" checkout -q main; git -C "$W" branch -q -D feat/pr1; git -C "$W" fetch -q origin
BR=feat/pr1; out="$(run OPEN_N=21 HEAD_PR=9)"; rc=$?; unset BR
WTD="$(ls -d "$T"/wt/widget__feat-pr1 2>/dev/null)"
[ "$rc" = 0 ] && [ -n "$WTD" ] && [ "$(git -C "$WTD" rev-parse HEAD)" = "$PRSHA" ] && [ "$(git -C "$WTD" rev-parse --abbrev-ref HEAD)" = feat/pr1 ] && ok "allow path, remote-only branch: worktree HEAD == origin/feat/pr1, no start commit" || no "remote-only branch not tracked (rc=$rc head=$( [ -n "$WTD" ] && git -C "$WTD" rev-parse HEAD) want=$PRSHA): $out"
# CAP-P1-1216: drafts do not count (the count query filters isDraft), and WT_PRIORITY=p1 is never held by the cap.
out="$(run OPEN_N=21)"; grep -q 'isDraft' "$T/gh.args" && ok "the count asks for isDraft (drafts are filtered out)" || no "count does not filter drafts: $(cat "$T/gh.args" 2>/dev/null)"
BR=fix/p1-urgent; out="$(run OPEN_N=99 WT_PRIORITY=p1)"; rc=$?; unset BR
[ "$rc" != 4 ] && grep -q 'CAP-P1-1216' <<<"$out" && ok "WT_PRIORITY=p1: allowed over the cap and logged" || no "p1 held by the cap (rc=$rc): $out"
grep -q 'OS_OPEN_PR_CAP="${OS_OPEN_PR_CAP:-1000}"' "$ROOT/os/config/os.env" && ok "the default lives in os/config/os.env (1000 = no cap)" || no "os.env lacks OS_OPEN_PR_CAP=1000"

echo "open-pr-cap: $p passed, $f failed"
[ "$f" -eq 0 ]
