#!/usr/bin/env bash
# Test for ops/gitleaks-scan.sh and its callers. Run: bash os/ops/tests/gitleaks-scan.test.sh
# Runs with a stub gitleaks (the CI runner has none), and again with the real one when it is installed.
set -u
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
SCAN="$ROOT/ops/gitleaks-scan.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# built at run time, so no key-shaped literal sits in this repo
SECRET="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)"

# the stub behaves like gitleaks where it matters: it reads `git log -p`, and reports "no leaks" when git fails
mkdir -p "$T/stub"
cat > "$T/stub/gitleaks" <<'STUB'
#!/usr/bin/env bash
opts="--full-history --all"
for a in "$@"; do case "$a" in --log-opts=*) opts="${a#--log-opts=}" ;; esac; done
# shellcheck disable=SC2086
out="$(git log -p -U0 $opts 2>/dev/null)" || { echo "0 commits scanned." >&2; exit 0; }
# like gitleaks, it reads no commit out of coloured output
echo "$(printf '%s\n' "$out" | grep -cE '^commit [0-9a-f]{40}') commits scanned." >&2
printf '%s' "$out" | grep -qE '^\+.*ghp_[A-Za-z0-9]{36}' && { echo "leaks found: 1" >&2; exit 1; }
exit 0
STUB
chmod +x "$T/stub/gitleaks"

# a git that cannot do remerge (too old, or a broken object): gitleaks would report "no leaks"
mkdir -p "$T/oldgit"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in --diff-merges=remerge) echo "fatal: invalid value for --diff-merges" >&2; exit 128 ;; esac; done\nexec "%s" "$@"\n' "$(command -v git)" > "$T/oldgit/git"
chmod +x "$T/oldgit/git"

# a gitleaks that reads nothing and says all is well
mkdir -p "$T/blind"
printf '#!/bin/sh\necho "0 commits scanned." >&2\nexit 0\n' > "$T/blind/gitleaks"
chmod +x "$T/blind/gitleaks"

fail=0; n=0
check() { # name want(pass|refuse) command...
  local name="$1" want="$2" rc out; shift 2; n=$((n + 1))
  out="$(cd "$R" && "$@" 2>&1)"; rc=$?
  if { [ "$want" = pass ] && [ "$rc" -ne 0 ]; } || { [ "$want" = refuse ] && [ "$rc" -eq 0 ]; }; then
    echo "FAIL [$LABEL] $name: want $want, rc=$rc"; printf '%s\n' "$out" | tail -5; fail=$((fail + 1))
  fi
}
commit() { git add -A && git commit -q -m "$1"; }
fresh() { # a repo on branch `work`, one commit ahead of main, with main one commit ahead too
  R="$T/r$n"; rm -rf "$R"; git init -q -b main "$R"; cd "$R" || exit 1
  printf 'a\n' > f; printf 'g\n' > g; printf 'k\n' > k; printf '\0\1bin\n' > bin; commit base
  git checkout -q -b work; printf 'b\n' > f; printf '\0\2bin\n' > bin; git mv g h; printf 'kk\n' > k; commit work
  git checkout -q main; printf 'c\n' > f; printf '\0\3bin\n' > bin; git mv g i; git rm -q k; commit main-moves
  git checkout -q work
}
merge_main() { # [line typed while resolving]: content, binary, rename/rename and modify/delete conflicts
  git merge -q --no-commit main >/dev/null 2>&1
  printf 'resolved\n%s\n' "${1:-}" > f; printf '\0\4bin\n' > bin; commit merge
}

run_cases() {
  fresh; merge_main
  check "clean merge of main" pass bash "$SCAN" main..HEAD
  check "clean history" pass bash "$SCAN" --all
  fresh; merge_main "token = \"$SECRET\""
  check "secret typed into a merge resolution" refuse bash "$SCAN" main..HEAD
  check "secret typed into a merge resolution, full history" refuse bash "$SCAN" --all
  # behind a later, messy merge: its conflict headers must not stop the reading
  git checkout -q main; printf 'd\n' > f; commit main-again; git checkout -q work
  git merge -q --no-commit main >/dev/null 2>&1; printf 'resolved again\n' > f; commit merge-again
  check "secret in an older merge behind a later one" refuse bash "$SCAN" main..HEAD
  fresh; printf '%s\n' "$SECRET" > s; commit add; git rm -q s; commit drop
  check "secret in an ordinary commit, removed later (today's scan)" refuse bash "$SCAN" main..HEAD
  fresh; git checkout -q -b one main; echo 1 > one; commit one; git checkout -q -b two main; echo 2 > two; commit two
  git checkout -q work; git reset -q --hard main; git merge -q --no-commit one two >/dev/null 2>&1; printf '%s\n' "$SECRET" > s; commit octopus
  check "secret typed into an octopus merge" refuse bash "$SCAN" main..HEAD
  fresh; merge_main
  check "git fails on the merge pass" refuse env PATH="$T/oldgit:$PATH" bash "$SCAN" main..HEAD
  fresh; git config color.ui always; git config color.diff always
  check "coloured git config, clean" pass bash "$SCAN" main..HEAD
  printf '%s\n' "$SECRET" > s; commit add
  check "coloured git config, secret" refuse bash "$SCAN" main..HEAD
  fresh; printf 'x\n' > x; commit x
  check "gitleaks reads none of the commits" refuse env PATH="$T/blind:$PATH" bash "$SCAN" main..HEAD
  # nothing to read is not blindness
  fresh; git rm -q k; commit delete-only; git commit -q --allow-empty -m empty
  check "only deletions and an empty commit" pass bash "$SCAN" HEAD~2..HEAD
  fresh; printf '{"lockfileVersion": 3}\n' > package-lock.json; commit lock
  check "only a file the default rules skip" pass bash "$SCAN" HEAD~1..HEAD
  fresh
  check "a range git cannot walk" refuse bash "$SCAN" 0000000000000000000000000000000000000001..HEAD

  # the pre-push gate reaches the same scan
  fresh; printf '[extend]\nuseDefault = true\n' > .gitleaks.toml; printf '{"prettier":"off"}\n' > .ebda-gate.json; commit config
  git update-ref refs/remotes/origin/main main; merge_main
  check "pre-push gate, clean" pass env PRE_PUSH_ACTION_PINS= PRE_PUSH_EXTRA= bash "$ROOT/ops/pre-push-gate.sh"
  git reset -q --hard HEAD~1; merge_main "token = \"$SECRET\""
  check "pre-push gate, secret in a merge resolution" refuse env PRE_PUSH_ACTION_PINS= PRE_PUSH_EXTRA= bash "$ROOT/ops/pre-push-gate.sh"
}

OLDPATH="$PATH"
LABEL=stub; PATH="$T/stub:$OLDPATH"; run_cases
PATH="$OLDPATH"
if command -v gitleaks >/dev/null 2>&1; then LABEL="gitleaks $(gitleaks version)"; run_cases; fi

# no gitleaks: the helper itself never reports a pass
LABEL=none; mkdir -p "$T/minbin"; for c in bash git dirname; do ln -sf "$(command -v "$c")" "$T/minbin/$c"; done
fresh
check "gitleaks missing" refuse env PATH="$T/minbin" bash "$SCAN" main..HEAD

# one place holds the flags: every other caller goes through the helper
n=$((n + 1))
others="$(cd "$ROOT" && git grep -nE '^[^#]*gitleaks (detect|git)( |$)' -- '*.sh' '*.yml' '*.yaml' ':!ops/gitleaks-scan.sh' ':!os/ops/tests')"
[ -z "$others" ] || { echo "FAIL a gitleaks range scan outside ops/gitleaks-scan.sh:"; echo "$others"; fail=$((fail + 1)); }

if [ "$fail" -eq 0 ]; then echo "gitleaks-scan tests: $n checks OK"; else echo "$fail of $n FAILED"; exit 1; fi
