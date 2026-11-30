#!/usr/bin/env bash
# Constitution M05: new-task-worktree.sh refuses a new worktree when the repo has more open PRs than OS_OPEN_PR_CAP (default 15, os/config/os.env).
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
[ "$1 $2" = "pr list" ] && { echo "$*" > "$T/gh.args"; echo "${OPEN_N:-0}"; exit 0; }
exit 1
STUB
chmod +x "$T/bin/gh"
run() { env -i HOME="$T/home" PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" T="$T" OS_PROJECTS_DIR="$T/proj" PROJECTS_ROOT="$T/proj" OS_WORKTREE_ROOT="$T/wt" \
  WT_MIN_FREE_GB=0 WT_SKIP_DEPS=1 EBDA_OS_LOCAL_ENV="$T/none.env" "$@" bash "$NTW" widget feat/x 2>&1; }

out="$(OPEN_N=16 run OPEN_N=16)"; rc=$?
[ "$rc" = 4 ] && grep -q "16 open PRs, above the cap of 15" <<<"$out" && ok "16 open PRs: refused (exit 4), message names the cap" || no "16 open not refused (rc=$rc): $out"
grep -q -- "--repo Acme/widget" "$T/gh.args" && grep -q -- "--state open" "$T/gh.args" && ok "counts gh pr list --state open for the target repo" || no "wrong gh args: $(cat "$T/gh.args" 2>/dev/null)"
out="$(run OPEN_N=15)"; rc=$?
[ "$rc" != 4 ] && ! grep -q "above the cap" <<<"$out" && ok "15 open PRs (at the cap): not refused by the cap" || no "15 refused (rc=$rc)"
out="$(run OPEN_N=5 OS_OPEN_PR_CAP=3)"; rc=$?
[ "$rc" = 4 ] && grep -q "above the cap of 3" <<<"$out" && ok "OS_OPEN_PR_CAP overrides the cap" || no "override ignored (rc=$rc)"
out="$(run OPEN_N=40 WT_FORCE=1)"; rc=$?
[ "$rc" != 4 ] && ok "WT_FORCE=1 overrides" || no "WT_FORCE ignored"
out="$(run GH_FAIL=1)"; rc=$?
[ "$rc" != 4 ] && ! grep -q "above the cap" <<<"$out" && ok "unreadable GitHub does not block (WIP limit, not a safety gate)" || no "GH failure blocked (rc=$rc)"
grep -q 'OS_OPEN_PR_CAP="${OS_OPEN_PR_CAP:-15}"' "$ROOT/os/config/os.env" && ok "cap lives in os/config/os.env (default 15)" || no "os.env lacks OS_OPEN_PR_CAP=15"

echo "open-pr-cap: $p passed, $f failed"
[ "$f" -eq 0 ]
