#!/usr/bin/env bash
# hooks-installed-check.sh [worktree-dir] - fail LOUD when a repo's git hooks are declared but not installed.
#
# WHY (2026-11-30): a builder worktree of ebda-store had `core.hooksPath=.husky/_` (shared repo config) but no
# `.husky/_` directory (husky's gitignored stubs; its `prepare` step never ran in a linked worktree). git silently runs
# NO hook when the hooks directory is missing, so three pushes went out ungated and CI later failed a check the
# pre-push gate would have caught. A declared-but-uninstalled gate fails OPEN; this makes it fail closed.
#
# Exit 0: no repo-level core.hooksPath (the global dispatcher applies), or the hooks dir is present and, for a husky
#         layout, pre-push exists and is executable. Exit 1: broken, one-line reason + the repair command on stderr.
# Exit 2: usage (not a git worktree). Agents: run it before `git push` in any worktree not made by new-task-worktree.sh.
# Husky layout = hooksPath whose basename is `_`, or a sibling user hook `<hooksPath>/../pre-push` (what `.husky/_/h` runs).
set -uo pipefail
WT="$(cd "${1:-.}" 2>/dev/null && pwd -P)" || { echo "hooks-installed-check: bad dir ${1:-.}" >&2; exit 2; }
TOP="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$WT" rev-parse --show-toplevel 2>/dev/null)" \
  || { echo "hooks-installed-check: $WT is not a git worktree" >&2; exit 2; }
# --local: only a repo-declared path is this check's business; the global ~/.claude/git-hooks dispatcher is not.
hp="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$TOP" config --local --get core.hooksPath 2>/dev/null || true)"
[ -n "$hp" ] || exit 0
case "$hp" in /*) dir="$hp" ;; *) dir="$TOP/$hp" ;; esac
fix="bash \$HOME/.claude/scripts/wt-deps.sh $TOP"
if [ ! -d "$dir" ]; then
  echo "HOOKS NOT INSTALLED: core.hooksPath=$hp but $dir does not exist (husky prepare never ran) - git will run NO hooks. Fix: $fix" >&2; exit 1
fi
husky_layout=0
{ [ "$(basename "$hp")" = "_" ] || [ -e "$(dirname "$dir")/pre-push" ]; } && husky_layout=1
if [ "$husky_layout" = 1 ]; then
  if [ ! -e "$dir/pre-push" ]; then echo "HOOKS NOT INSTALLED: $dir/pre-push is missing - pushes from $TOP would be ungated. Fix: $fix" >&2; exit 1; fi
  if [ ! -e "$dir/h" ]; then echo "HOOKS NOT INSTALLED: $dir/h (husky's dispatcher) is missing - the stubs would run nothing. Fix: $fix" >&2; exit 1; fi
  if [ ! -x "$dir/pre-push" ]; then echo "HOOKS NOT INSTALLED: $dir/pre-push is not executable - git skips it silently. Fix: $fix" >&2; exit 1; fi
fi
exit 0
