#!/usr/bin/env bash
# ops/worktree-cleanup.sh — generated untracked artifacts (.local/, apps/*/AGENTS.md written by `next dev`, test and build
# output dirs) must not make a merged worktree look dirty. 2026-12-01: removed=0, kept 112, because every builder worktree
# held `.local/state/gh/device-id` + `apps/web/AGENTS.md`. Every OTHER dirt (real untracked source, look-alike paths,
# tracked or staged edits), unmerged branches and fresh worktrees must still be kept.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${WTC_SCRIPT:-$HERE/../worktree-cleanup.sh}"   # WTC_SCRIPT: point at an older copy to show RED
pass=0; fail=0
ok(){ if [ "$2" = "$3" ]; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 — got '$2' want '$3'"; fail=$((fail+1)); fi; }
has(){ if grep -q "$3" <<<"$2"; then echo "PASS: $1"; pass=$((pass+1)); else echo "FAIL: $1 — output lacked '$3'"; fail=$((fail+1)); fi; }
hasnt(){ if grep -q "$3" <<<"$2"; then echo "FAIL: $1 — output contained '$3'"; fail=$((fail+1)); else echo "PASS: $1"; pass=$((pass+1)); fi; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export PROJECTS_DIR="$TMP/projects" WORKTREES_DIR="$TMP/projects/_worktrees"
mkdir -p "$PROJECTS_DIR" "$WORKTREES_DIR"

# Isolate HOME. `os-state.sh`'s `require_projects_access` is a macOS TCC canary
# that probes a HARDCODED `$HOME/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-store/.git`,
# independently of the PROJECTS_DIR this test points the script at. On Linux CI
# that path does not exist, so the canary returned 1 and worktree-cleanup.sh
# took its `|| exit 0` branch: it did nothing, printed nothing, and exited 0.
# Every assertion here then failed for one reason — INCLUDING the empty-layout
# positive control, which reported exit 0 instead of 1 and so could not tell
# "discovered nothing" from "never ran". That is why this suite passed on macOS
# (where the real canary path exists) and failed 10/15 on CI.
#
# Giving the fixture its own HOME satisfies the canary without touching the
# shared guard 24 ops scripts depend on, and keeps anything os-state writes
# (`~/.whisky-os-state/`) inside the temp dir instead of the developer's real one.
export HOME="$TMP/home"
export OS_SSD_ROOT="$TMP/no-ssd"   # never touch the real /Volumes/Ebda (lib/wt-roots.sh)
mkdir -p "$HOME/Desktop/projects/Ebda-AI-Studio/internal-projects/ebda-store/.git"

# mkrepo <name> <default-branch>
mkrepo() {
  local name="$1" def="$2" root="$PROJECTS_DIR/Ebda-AI-Studio/internal-projects/$1" bare="$TMP/origin-$1.git"
  git init -q --bare -b "$def" "$bare"
  git init -q -b "$def" "$root"
  git -C "$root" config user.email t@t; git -C "$root" config user.name t
  echo seed > "$root/f"; git -C "$root" add f; git -C "$root" commit -qm seed
  git -C "$root" remote add origin "$bare"; git -C "$root" push -q -u origin "$def"
  git -C "$root" remote set-head origin "$def" >/dev/null 2>&1
}
# mkworktree <repo> <branch> <merged:yes|no>
mkworktree() {
  local root="$PROJECTS_DIR/Ebda-AI-Studio/internal-projects/$1" br="$2" merged="$3" def wt
  def="$(git -C "$root" rev-parse --abbrev-ref HEAD)"
  wt="$WORKTREES_DIR/$1__$(printf '%s' "$br" | tr '/' '-')"
  git -C "$root" fetch -q origin "$def"
  # Base every branch on the CURRENT origin tip, so "merged" branches really do
  # fast-forward the default branch (an older base is rejected non-fast-forward
  # and the branch is then NOT an ancestor — which silently skipped two cases).
  git -C "$root" worktree add -q -b "$br" "$wt" "origin/$def" >/dev/null 2>&1
  echo "$br" > "$wt/w"; git -C "$wt" add w; git -C "$wt" commit -qm "$br"
  if [ "$merged" = yes ]; then
    git -C "$root" push -q origin "$br:$def"        # branch is now an ancestor of origin/<def>
    git -C "$root" fetch -q origin "$def"
  fi
  printf '%s' "$wt"
}
age() { touch -t 202601010000 "$1"; }   # make a worktree cold

mkdir -p "$TMP/bin"; printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/gh"; chmod +x "$TMP/bin/gh"; export PATH="$TMP/bin:$PATH"   # no network: no PR is ever "merged"
mkrepo gen-app main
# a tracked AGENTS.md in apps/admin (as in ebda-store) so a tracked modification case exists
R="$PROJECTS_DIR/Ebda-AI-Studio/internal-projects/gen-app"
mkdir -p "$R/apps/admin"; echo tracked > "$R/apps/admin/AGENTS.md"; git -C "$R" add apps/admin/AGENTS.md
git -C "$R" commit -qm agents; git -C "$R" push -q origin main

MARK='<!-- BEGIN:nextjs-agent-rules -->'
gen_artifacts() {  # the exact generated set seen on the machine, plus the other allowlisted dirs
  local wt="$1"
  mkdir -p "$wt/.local/state/gh" "$wt/apps/web" "$wt/playwright-report" "$wt/test-results" "$wt/.wrangler/tmp" "$wt/.next/cache" "$wt/.turbo"
  echo id > "$wt/.local/state/gh/device-id"
  printf '%s\n# generated\n' "$MARK" > "$wt/apps/web/AGENTS.md"
  echo h > "$wt/playwright-report/index.html"; echo r > "$wt/test-results/.last-run.json"
  echo w > "$wt/.wrangler/tmp/x"; echo n > "$wt/.next/cache/x"; echo t > "$wt/.turbo/x"
}
W_A=$(mkworktree gen-app feat/a-only-artifacts yes); gen_artifacts "$W_A"; age "$W_A"
W_B=$(mkworktree gen-app feat/b-real-untracked yes); gen_artifacts "$W_B"; mkdir -p "$W_B/src"; echo x > "$W_B/src/real.ts"; age "$W_B"
W_C1=$(mkworktree gen-app feat/c1-lookalike-local yes); mkdir -p "$W_C1/src/.local"; echo s > "$W_C1/src/.local/x.ts"; age "$W_C1"
W_C2=$(mkworktree gen-app feat/c2-lookalike-agents yes); mkdir -p "$W_C2/apps/web/sub"; printf '%s\n' "$MARK" > "$W_C2/apps/web/sub/AGENTS.md"; age "$W_C2"
W_C3=$(mkworktree gen-app feat/c3-handwritten-agents yes); mkdir -p "$W_C3/apps/web"; echo "my own notes" > "$W_C3/apps/web/AGENTS.md"; age "$W_C3"
W_C4=$(mkworktree gen-app feat/c4-local-sibling yes); gen_artifacts "$W_C4"; echo k > "$W_C4/.local-keep"; age "$W_C4"
W_D=$(mkworktree gen-app feat/d-tracked-mod yes); gen_artifacts "$W_D"; echo changed >> "$W_D/apps/admin/AGENTS.md"; age "$W_D"
W_D2=$(mkworktree gen-app feat/d2-staged yes); echo s > "$W_D2/staged.txt"; git -C "$W_D2" add staged.txt; age "$W_D2"
W_E=$(mkworktree gen-app feat/e-unmerged no); gen_artifacts "$W_E"; age "$W_E"
W_F=$(mkworktree gen-app feat/f-fresh yes); gen_artifacts "$W_F"      # left fresh on purpose
W_G=$(mkworktree gen-app feat/g-sleeper yes); age "$W_G"                # clean control

gone(){ [ -d "$1" ] && echo present || echo gone; }
before="$(for w in "$W_A" "$W_B" "$W_C1" "$W_C2" "$W_C3" "$W_C4" "$W_D" "$W_D2" "$W_E" "$W_F" "$W_G"; do gone "$w"; done | sort | uniq -c | tr -s ' ' | tr '\n' ';')"

# --- dry-run: reports, changes nothing ----------------------------------------
dry="$(bash "$SCRIPT" --dry-run 2>&1)"; drc=$?
ok   "dry-run exits 0"                                       "$drc" "0"
has  "dry-run says it would remove the artifacts-only tree"  "$dry" "WOULD remove merged worktree: feat/a-only-artifacts"
has  "dry-run says it would remove the clean control"        "$dry" "WOULD remove merged worktree: feat/g-sleeper"
has  "dry-run explains an unmerged keep"                     "$dry" "kept (not merged): feat/e-unmerged"
has  "dry-run explains a dirty keep"                         "$dry" "kept (uncommitted changes): feat/b-real-untracked"
has  "dry-run explains a fresh keep"                         "$dry" "kept (touched < 120m ago): feat/f-fresh"
has  "dry-run prints counts"                                 "$dry" "dry-run: would remove=2 .*not-merged=1 uncommitted=7 fresh=1"
after="$(for w in "$W_A" "$W_B" "$W_C1" "$W_C2" "$W_C3" "$W_C4" "$W_D" "$W_D2" "$W_E" "$W_F" "$W_G"; do gone "$w"; done | sort | uniq -c | tr -s ' ' | tr '\n' ';')"
ok   "dry-run removed nothing"                               "$after" "$before"
ok   "dry-run left the artifacts in place"                   "$([ -f "$W_A/.local/state/gh/device-id" ] && echo yes || echo no)" "yes"

# --- real run -----------------------------------------------------------------
out="$(bash "$SCRIPT" 2>&1)"; rc=$?
ok   "real run exits 0"                                                           "$rc" "0"
ok   "(a) merged, only allowlisted artifacts: REMOVED"                            "$(gone "$W_A")"  "gone"
ok   "(a) clean merged control: REMOVED"                                          "$(gone "$W_G")"  "gone"
ok   "(b) merged + real untracked source file: KEPT"                              "$(gone "$W_B")"  "present"
ok   "(b) its real file is intact"                                                "$(cat "$W_B/src/real.ts" 2>/dev/null)" "x"
ok   "(c) src/.local/x.ts look-alike: KEPT"                                       "$(gone "$W_C1")" "present"
ok   "(c) apps/web/sub/AGENTS.md look-alike: KEPT"                                "$(gone "$W_C2")" "present"
ok   "(c) hand-written apps/web/AGENTS.md (no generator marker): KEPT"            "$(gone "$W_C3")" "present"
ok   "(c) .local-keep sibling (prefix look-alike): KEPT"                          "$(gone "$W_C4")" "present"
ok   "(d) tracked modification of apps/admin/AGENTS.md: KEPT"                     "$(gone "$W_D")"  "present"
ok   "(d) staged change: KEPT"                                                    "$(gone "$W_D2")" "present"
ok   "(e) unmerged branch: KEPT"                                                  "$(gone "$W_E")"  "present"
ok   "(f) recently touched: KEPT"                                                 "$(gone "$W_F")"  "present"
ok   "(e) unmerged branch still exists"                                           "$(git -C "$R" rev-parse --verify -q feat/e-unmerged >/dev/null && echo yes || echo no)" "yes"
ok   "root checkout untouched"                                                    "$([ -d "$R/.git" ] && echo yes || echo no)" "yes"
has  "reports removals"                                                           "$out" "worktrees removed=2"

echo "---- $pass passed, $fail failed"
[ "$fail" -eq 0 ]
