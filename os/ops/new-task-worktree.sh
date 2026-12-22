#!/usr/bin/env bash
# Isolated worktree per session/task — so concurrent Claude sessions never fight
# over a repo's ROOT checkout (the cause of branch collisions + stray commits).
#
# RULE: the repo root checkout stays on `main` and is never worked in. ALL active
# work happens in a per-task worktree created by this script.
#
# Usage: new-task-worktree.sh <repo-name> <branch>
#   new-task-worktree.sh ebda-store feat/mfa
#   new-task-worktree.sh ebda-whatsapp fix/native-cart
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -euo pipefail

REPO="${1:?repo dir name under $OS_PROJECTS_DIR, e.g. ebda-store}"
BRANCH="${2:?branch name, e.g. feat/mfa or fix/foo}"
# Resolve the repo through the ONE layout definition (lib/projects-layout.sh):
# business-folder slots first (2026-09-25), legacy compat paths last.
# shellcheck source=/dev/null
. "$(dirname "$0")/lib/projects-layout.sh"
# shellcheck source=lib/wt-roots.sh
. "$(dirname "$0")/lib/wt-roots.sh"
ROOT="$(resolve_repo_dir "$REPO" || echo "$OS_PROJECTS_DIR/$REPO")"

# Session awareness (2026-07-12): warn when OTHER live Claude sessions are
# already working in this repo's tree — the collision class behind stray
# commits + stash conflicts. Advisory only, never blocks.
if [ -x "$HOME/.claude/scripts/sessions-live.sh" ]; then
  others=$(bash "$HOME/.claude/scripts/sessions-live.sh" 2>/dev/null | grep -F "$REPO" || true)
  [ -n "$others" ] && printf '⚠️  other live session(s) in %s:\n%s\n' "$REPO" "$others"
fi
[ -d "$ROOT/.git" ] || { echo "ERROR: no git repo at $ROOT"; exit 1; }

# Disk guard (2026-10-24): a full host disk fails CI runner jobs and degrades the Mac (the native runners share this disk).
# Refuse to add another worktree under WT_MIN_FREE_GB (default 30) free. WT_FORCE=1 overrides.
MIN_FREE_GB="${WT_MIN_FREE_GB:-30}"
# The floor measures the volume the worktree will be CREATED on (SSD, override or internal), not $HOME.
WT_ROOT_DIR="$(wt_worktree_root)"
wt_warn_fallback
free_kb="$(wt_free_kb "$WT_ROOT_DIR")"
if [ "${WT_FORCE:-0}" != "1" ] && [ "${free_kb:-0}" -lt $((MIN_FREE_GB*1024*1024)) ]; then
  printf 'REFUSING: host has %s GB free (< %s GB). A full disk fails CI runner jobs and degrades the Mac.\n' "$((free_kb/1024/1024))" "$MIN_FREE_GB" >&2
  # NO du scan here. `du -sk` over _worktrees/_backups/caches took 5+ MINUTES on a loaded host (2026-10-25) and ran on
  # EVERY refused call, adding disk I/O at exactly the moment the host was starved. The floor check needs only df.
  # The per-directory breakdown is opt-in: WT_REPORT=1, or run ops/worktree-report.sh.
  if [ "${WT_REPORT:-0}" = "1" ]; then
    echo "Top space users:" >&2
    du -sk "$WT_ROOT_DIR" "$OS_PROJECTS_DIR/_backups" "$HOME/.cache" "$HOME/Library/Caches" 2>/dev/null \
      | sort -rn | awk '{printf "  %6.1f GB  %s\n",$1/1048576,$2}' >&2
    echo "  largest worktrees:" >&2
    find "$WT_ROOT_DIR" -mindepth 1 -maxdepth 6 -type d -name '*__*' -prune -exec du -sk {} + 2>/dev/null \
      | sort -rn | head -8 | awk '{printf "  %6.1f GB  %s\n",$1/1048576,$2}' >&2
  else
    echo "  (space breakdown skipped: it is slow on a busy host. WT_REPORT=1 $0 $* , or bash ~/.claude/scripts/worktree-report.sh)" >&2
  fi
  echo "Cleanup: bash ~/.claude/scripts/workspace-hygiene.sh   (removes merged trees + node_modules of merged PRs; never one in use)" >&2
  echo "Override once: WT_FORCE=1 $0 $*" >&2
  exit 3
fi

# Open-PR cap: OFF by default (OS_OPEN_PR_CAP=1000 in os/config/os.env; PR-CAP-OFF-1221, NO-CAPS-1222). Set a lower value to limit one repo:
# then too many open PRs for the repo = no new worktree.
# Unreadable GitHub (no gh, no network, no origin slug) cannot be counted, so it does not block (the cap is a WIP limit, not a safety gate).
# WT_FORCE=1 overrides, like the disk floor. The cap is per repo, counted with `gh pr list --state open`.
# PR-CAP-EXISTING-1 (Ahmad 2026-12-14): above the cap a NEW branch is still refused, but a branch that already has an OPEN PR in
# this repo is allowed (a fixer must be able to resume work on a PR that is already counted). Looked up with
# `gh pr list --head "$BRANCH" --state open`; if that lookup errors or finds nothing, behave as before (refuse at the cap).
# CAP-P1-1216 (Ahmad 2026-12-16: "remove the cap or raise in those situations"): drafts do not count (they hold no review/CI
# slot), and urgent work never waits on the cap: WT_PRIORITY=p1 (P1 finding, money, security, red main) is allowed over it
# and logged.
CAP="${OS_OPEN_PR_CAP:-1000}"
SLUGPATH="$(git -C "$ROOT" remote get-url origin 2>/dev/null | sed -E 's#/+$##; s#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
if [ "${WT_PRIORITY:-}" = "p1" ]; then
  printf 'ALLOWED regardless of the open-PR cap: WT_PRIORITY=p1 for %s (CAP-P1-1216).\n' "$BRANCH" >&2
elif [ "${WT_FORCE:-0}" != "1" ] && [ -n "$SLUGPATH" ]; then
  open_n="$(gh pr list --repo "$SLUGPATH" --state open --limit 200 --json number,isDraft --jq '[.[] | select(.isDraft | not)] | length' 2>/dev/null || true)"
  case "$open_n" in ''|*[!0-9]*) ;; *)
    if [ "$open_n" -gt "$CAP" ]; then
      existing_pr="$(gh pr list --repo "$SLUGPATH" --state open --head "$BRANCH" --json number --jq '.[0].number // empty' 2>/dev/null || true)"
      case "$existing_pr" in ''|*[!0-9]*) existing_pr="" ;; esac
      if [ -n "$existing_pr" ]; then
        printf 'ALLOWED over the cap: %s has %s open PRs (cap %s) but branch %s already has open PR #%s (PR-CAP-EXISTING-1).\n' "$SLUGPATH" "$open_n" "$CAP" "$BRANCH" "$existing_pr" >&2
      else
      printf 'REFUSING: %s has %s open PRs, above the cap of %s (OS_OPEN_PR_CAP, constitution M05). Merge or close PRs first; WT_FORCE=1 overrides.\n' "$SLUGPATH" "$open_n" "$CAP" >&2
      exit 4
      fi
    fi ;;
  esac
fi

SLUG="$(printf '%s' "$BRANCH" | tr '/' '-')"
WT="$WT_ROOT_DIR/${REPO}__${SLUG}"
# Already created on the OTHER volume (e.g. before the SSD was mounted)? Reuse it rather than make a twin.
for _r in $(wt_all_roots); do
  [ -d "$_r/${REPO}__${SLUG}" ] && { WT="$_r/${REPO}__${SLUG}"; break; }
done
mkdir -p "$(dirname "$WT")"

git -C "$ROOT" fetch origin -q
# Detect the repo's actual default branch — foundation is 'master', most are 'main';
# don't hardcode (2026-07-22: hardcoded 'main' errored on every master-default repo).
DEF="$(git -C "$ROOT" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')"
[ -z "$DEF" ] && DEF="$(git -C "$ROOT" remote show origin 2>/dev/null | sed -n 's/.*HEAD branch: //p' | head -1)"
if [ -z "$DEF" ]; then for b in main master; do git -C "$ROOT" show-ref --verify --quiet "refs/remotes/origin/$b" && { DEF="$b"; break; }; done; fi
[ -z "$DEF" ] && DEF="main"
if grep -qx "worktree $WT" < <(git -C "$ROOT" worktree list --porcelain); then
  echo "already exists: $WT"; bash "$(dirname "$0")/hooks-installed-check.sh" "$WT" || exit 1; exit 0
fi
# Reuse the branch if it already exists (e.g. resuming), else create off fresh default.
if git -C "$ROOT" show-ref --verify --quiet "refs/heads/$BRANCH"; then
  git -C "$ROOT" worktree add "$WT" "$BRANCH"
elif git -C "$ROOT" show-ref --verify --quiet "refs/remotes/origin/$BRANCH"; then
  # PR-CAP-EXISTING-1: the branch exists only on origin (an open PR's branch): track it, never start a new branch off $DEF
  # (pushing that would diverge from / clobber the PR). No start commit: the branch already has its own commits.
  git -C "$ROOT" worktree add --track -b "$BRANCH" "$WT" "origin/$BRANCH"
else
  git -C "$ROOT" worktree add "$WT" -b "$BRANCH" "origin/$DEF"
  # Empty start commit (2026-10-25): a brand-new branch sits at origin/$DEF, 0 commits ahead - indistinguishable from
  # "fully merged" by ancestry alone, so the post-merge sweep deleted a fresh worktree and its uncommitted plan.
  # One commit ahead makes it unmistakably live. Conventional message so commitlint hooks accept it; never fatal.
  git -C "$WT" commit -q --allow-empty -m "chore: start $BRANCH" \
    || echo "WARN: could not make the empty start commit in $WT - make one by hand: git commit --allow-empty -m 'chore: start $BRANCH'" >&2
fi
# Deps via the shared APFS-clone cache (near-zero disk). Non-fatal; WT_SKIP_DEPS=1 to skip.
if [ "${WT_SKIP_DEPS:-0}" != "1" ] && [ -f "$WT/package.json" ] && [ -x "$(dirname "$0")/wt-deps.sh" ]; then
  bash "$(dirname "$0")/wt-deps.sh" "$WT" || echo "WARN: wt-deps failed - run: wt-deps.sh $WT" >&2
fi
# Hooks gate (2026-11-30): a repo that declares core.hooksPath (husky -> .husky/_) but has no such dir in the new worktree runs
# NO pre-push hook, silently (ebda-store: three ungated pushes). wt-deps.sh repairs it; this refuses to report success otherwise.
# Runs even with WT_SKIP_DEPS=1 / no package.json: skipping deps never excuses a fail-open gate.
if ! bash "$(dirname "$0")/hooks-installed-check.sh" "$WT"; then
  echo "ERROR: worktree $WT was created but its git hooks are not installed - do NOT push from it until fixed." >&2; exit 1
fi
# LEARN-1222: warn (never block) when an open PR or a merge-queue entry already changes the same files. Before any commit, name the
# files you mean to change (WT_FILES="a b" new-task-worktree.sh ...); a resumed branch is compared on its own changes.
OVERLAP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-overlap.sh"
if [ -f "$OVERLAP" ]; then
  if [ -n "${WT_FILES:-}" ]; then
    # shellcheck disable=SC2086
    (cd "$WT" && bash "$OVERLAP" $WT_FILES) || true
  elif [ -n "$(git -C "$WT" diff --name-only "origin/$DEF...HEAD" 2>/dev/null)" ]; then
    (cd "$WT" && bash "$OVERLAP" --branch) || true
  fi
fi
echo "✅ worktree: $WT"
echo "   branch:   $BRANCH (off origin/$DEF)"
echo "   work HERE; never touch $ROOT (it stays on main). When done: PR, then run worktree-cleanup.sh."
