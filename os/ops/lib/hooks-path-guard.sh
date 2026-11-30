# shellcheck shell=bash
# lib/hooks-path-guard.sh - the ONE guard every hooks-dir WRITE path must pass (wt-deps.sh post_hooks: husky re-arm + clone).
# core.hooksPath is repo config, i.e. attacker-influenced: `..`, an absolute path or a symlinked component would make a
# repair rm/cp OUTSIDE the worktree. Reading/reporting (hooks-installed-check.sh) never needs this; WRITING always does.
#
# hooks_path_write_ok <worktree> <hooksPath>  -> 0 only when <worktree>/<hooksPath> is a plain path strictly inside the
# worktree: relative, no `..` component, no symlink in any existing component, parent resolves (pwd -P) under the real worktree.
# On refusal prints one reason to stderr and returns 1; the caller must SKIP the repair (never rm, never follow a link).
hooks_path_write_ok() {
  local wt="$1" hp="$2" real cur comp parent rp rest
  [ -n "$wt" ] && [ -n "$hp" ] || { echo "hooks-guard: empty worktree or hooksPath" >&2; return 1; }
  case "$hp" in /*) echo "hooks-guard: absolute core.hooksPath '$hp' - refusing to write" >&2; return 1 ;; esac
  case "/$hp/" in */../*|*/./*|*//*) echo "hooks-guard: core.hooksPath '$hp' has a '..', '.' or empty component - refusing to write" >&2; return 1 ;; esac
  real="$(cd "$wt" 2>/dev/null && pwd -P)" || { echo "hooks-guard: bad worktree $wt" >&2; return 1; }
  cur="$wt"; rest="$hp"
  while [ -n "$rest" ]; do
    comp="${rest%%/*}"; if [ "$comp" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
    cur="$cur/$comp"
    if [ -L "$cur" ]; then echo "hooks-guard: $cur is a symlink - refusing to write" >&2; return 1; fi
  done
  parent="$(dirname "$cur")"
  [ -d "$parent" ] || return 0   # parent not created yet: every existing component above was checked, mkdir -p makes plain dirs
  rp="$(cd "$parent" 2>/dev/null && pwd -P)" || { echo "hooks-guard: cannot resolve $parent" >&2; return 1; }
  case "$rp/" in "$real"/*) return 0 ;; esac
  echo "hooks-guard: $parent resolves outside the worktree - refusing to write" >&2; return 1
}
