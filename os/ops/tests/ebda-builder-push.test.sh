#!/usr/bin/env bash
# Test for ebda-builder-push.sh --rebase-onto, with a stubbed gh. Run: bash os/ops/tests/ebda-builder-push.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export BARE="$T/origin.git" LOCAL="$T/work" D="$T/state" EBDA_PUSH_REPO=Ebda-AI-Studio/test EBDA_PUSH_GH="$T/gh"
mkdir -p "$D"

# stub gh: answers only the calls the rebase mode makes
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
all="$*"
case "$all" in
  "api repos/"*"/git/ref/heads/main "*) cat "$D/main" ;;
  "api repos/"*"/git/ref/heads/"*) cat "$D/live" ;;
  "api graphql"*) cat "$D/held" ;;
  *"-X POST repos/"*"/git/blobs"*) echo "1111111111111111111111111111111111111111" ;;
  "api repos/"*"/git/commits/"*) git -C "$LOCAL" rev-parse "HEAD^{tree}" ;;
  *"-X POST repos/"*"/git/trees"*) git -C "$LOCAL" rev-parse "HEAD^{tree}" ;;
  *"-X POST repos/"*"/git/commits"*)
    f="${all##*--input }"; cp "$f" "$D/commit.json"
    base="$(jq -r '.parents[0]' "$f")"
    sha="$(git -C "$LOCAL" commit-tree "$(jq -r .tree "$f")" -p "$base" -m "stub")"
    git -C "$LOCAL" push -q "$BARE" "+$sha:refs/heads/_obj" >&2
    printf '{"sha":"%s","verification":{"verified":%s}}' "$sha" "$(cat "$D/verified")" ;;
  *"-X PATCH repos/"*"/git/refs/heads/"*)
    f="$(printf '%s' "$all" | sed -E 's/.*--input ([^ ]+).*/\1/')"; cp "$f" "$D/ref.json"
    git -C "$BARE" update-ref "refs/heads/${BRANCH}" "$(jq -r .sha "$f")"; jq -r .sha "$f" ;;
  *) echo "stub: unexpected call: $all" >&2; exit 9 ;;
esac
STUB
chmod +x "$T/gh"

export BRANCH=fix/x
git init -q --bare "$BARE"
git init -q -b main "$LOCAL"; cd "$LOCAL" || exit 1
git remote add origin "$BARE"
echo a > a.txt; echo b > b.txt; git add a.txt b.txt; git commit -q -m base
git push -q origin main
git checkout -q -b "$BRANCH"; echo feature > f.txt; git add f.txt; git rm -q b.txt; git commit -q -m "feature"; git push -q origin "$BRANCH"
OLDTIP="$(git rev-parse HEAD)"
git checkout -q main; echo m > m.txt; git add m.txt; git commit -q -m "main moves"; git push -q origin main
NEWMAIN="$(git rev-parse HEAD)"
git checkout -q "$BRANCH"; git rebase -q main
REBASED="$(git rev-parse HEAD)"; REBASED_TREE="$(git rev-parse 'HEAD^{tree}')"

reset_state() { echo "$NEWMAIN" > "$D/main"; echo "$OLDTIP" > "$D/live"; echo 0 > "$D/held"; echo true > "$D/verified"; rm -f "$D/commit.json" "$D/ref.json"; git -C "$BARE" update-ref "refs/heads/$BRANCH" "$OLDTIP"; git -C "$LOCAL" reset -q --hard "$REBASED"; }
fail=0; n=0
[ -z "$(git -C "$LOCAL" status --porcelain)" ] || { echo "setup dirty:"; git -C "$LOCAL" status --porcelain; }
expect_refused() { # name want-in-message args...
  local name="$1" want="$2"; shift 2; n=$((n + 1)); reset_state; eval "${PRE:-:}"
  out="$(cd "$LOCAL" && bash "$HERE/../ebda-builder-push.sh" "$@" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] || ! printf '%s' "$out" | grep -q "$want"; then echo "FAIL $name: rc=$rc out=$out"; fail=$((fail + 1)); fi
  n=$((n + 1)); [ ! -f "$D/ref.json" ] || { echo "FAIL $name: the ref was moved"; fail=$((fail + 1)); }
}

# 1. a queued PR is refused
PRE='echo 1 > '"$D/held" expect_refused "queued PR refused" "merge queue" --rebase-onto "$NEWMAIN"
# 2. a moved remote tip is refused (compare-and-swap)
PRE='echo dddddddddddddddddddddddddddddddddddddddd > '"$D/live" expect_refused "moved tip refused" "tip moved" --rebase-onto "$NEWMAIN"
# 3. a base that is not main's tip is refused
PRE='echo eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee > '"$D/main" expect_refused "stale base refused" "not main's tip" --rebase-onto "$NEWMAIN"
# 4. an unverified commit does not move the branch
PRE='echo false > '"$D/verified" expect_refused "unverified commit refused" "NOT verified" --rebase-onto "$NEWMAIN"
# 5. main is refused
n=$((n + 1)); git -C "$LOCAL" checkout -q main
out="$(cd "$LOCAL" && bash "$HERE/../ebda-builder-push.sh" --rebase-onto "$NEWMAIN" 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "refusing to publish main"; } || { echo "FAIL main refused: rc=$rc out=$out"; fail=$((fail + 1)); }
git -C "$LOCAL" checkout -q "$BRANCH"
# 6. HEAD not based on the base is refused
n=$((n + 1)); reset_state; git -C "$LOCAL" reset -q --hard "$OLDTIP"
out="$(cd "$LOCAL" && bash "$HERE/../ebda-builder-push.sh" --rebase-onto "$NEWMAIN" 2>&1)"; rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q "not based on"; } || { echo "FAIL unrebased refused: rc=$rc out=$out"; fail=$((fail + 1)); }

# 7. happy path: parent = base, force:true, tree = local tree, branch moved, local reset to it
reset_state; n=$((n + 1))
out="$(cd "$LOCAL" && bash "$HERE/../ebda-builder-push.sh" --rebase-onto "$NEWMAIN" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAIL happy path rc=$rc out=$out"; fail=$((fail + 1)); }
n=$((n + 1)); [ "$(jq -r '.parents | join(",")' "$D/commit.json" 2>/dev/null)" = "$NEWMAIN" ] || { echo "FAIL happy: parent is not the base"; fail=$((fail + 1)); }
n=$((n + 1)); [ "$(jq -r .force "$D/ref.json" 2>/dev/null)" = "true" ] || { echo "FAIL happy: ref update is not force:true"; fail=$((fail + 1)); }
n=$((n + 1)); [ "$(git -C "$BARE" rev-parse "refs/heads/$BRANCH^{tree}")" = "$REBASED_TREE" ] || { echo "FAIL happy: remote tree differs"; fail=$((fail + 1)); }
n=$((n + 1)); [ "$(git -C "$BARE" rev-parse "refs/heads/$BRANCH^")" = "$NEWMAIN" ] || { echo "FAIL happy: remote parent is not main's tip"; fail=$((fail + 1)); }
n=$((n + 1)); [ "$(git -C "$LOCAL" rev-parse HEAD)" = "$(git -C "$BARE" rev-parse "refs/heads/$BRANCH")" ] || { echo "FAIL happy: local not reset to remote"; fail=$((fail + 1)); }

# 8. PUSH-CHECKS-1222: the commit checks run on the whole branch before anything is published. A worktree made with plain
# `git worktree add` has no .husky/_, so git ran no hook on any of its commits.
export CALLS="$D/calls" RAN="$D/ran"
W2="$T/husky"; B2="$T/husky.git"
git init -q --bare "$B2"
git init -q -b main "$W2"; cd "$W2" || exit 1
git remote add origin "$B2"
mkdir -p .husky apps/api/src
printf '{"lint-staged":{"*":["secretlint"]}}\n' > package.json
printf 'node_modules\n.husky/_\n' > .gitignore
printf '#!/bin/sh\n' > .husky/pre-push
echo 'export default []' > apps/api/eslint.config.mjs
echo 'export default {}' > commitlint.config.js
git add package.json .gitignore .husky/pre-push apps/api/eslint.config.mjs commitlint.config.js; git commit -q -m "chore: base"
git push -q origin main
git config core.hooksPath .husky/_
git checkout -q -b fix/y; echo 'export const a = 1' > apps/api/src/a.ts; git add apps/api/src/a.ts; git commit -q -m "fix: a"
HEAD2="$(git rev-parse HEAD)"

# logging stub: any call at all means the script went past its checks
cat > "$T/gh-log" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"; exit 9
STUB
chmod +x "$T/gh-log"

tool() { # name: a fake tool that records how it was called and fails or dirties the tree on request
  cat > "$W2/node_modules/.bin/$1" <<'TOOL'
#!/usr/bin/env bash
name="$(basename "$0")"
echo "$name $(pwd -P) $*" >> "$RAN"
[ "${BREAK:-}" = "$name" ] && { echo "$name found a problem" >&2; exit 1; }
[ "${DIRTY:-}" = "$name" ] && echo "// reformatted" >> "$(git rev-parse --show-toplevel)/apps/api/src/a.ts"
exit 0
TOOL
  chmod +x "$W2/node_modules/.bin/$1"
}
install_hooks() { mkdir -p "$W2/.husky/_"; : > "$W2/.husky/_/h"; printf '#!/bin/sh\n' > "$W2/.husky/_/pre-push"; chmod +x "$W2/.husky/_/pre-push"; }
install_tools() { mkdir -p "$W2/node_modules/.bin"; tool lint-staged; tool eslint; tool commitlint; }
reset_w2() { rm -rf "$W2/node_modules" "$W2/.husky/_" "$CALLS" "$RAN"; git -C "$W2" reset -q --hard "$HEAD2"; install_hooks; install_tools; }
push_w2() { out="$(cd "$W2" && EBDA_PUSH_GH="$T/gh-log" bash "$HERE/../ebda-builder-push.sh" "$@" 2>&1)"; rc=$?; }
refused() { # name want-in-message
  n=$((n + 1))
  if [ "$rc" -eq 0 ] || ! printf '%s' "$out" | grep -q "$2"; then echo "FAIL $1: rc=$rc out=$out"; fail=$((fail + 1)); fi
  n=$((n + 1)); [ ! -f "$CALLS" ] || { echo "FAIL $1: gh was called: $(cat "$CALLS")"; fail=$((fail + 1)); }
}

reset_w2; rm -rf "$W2/.husky/_"; push_w2; refused "no .husky/_" "HOOKS NOT INSTALLED"
reset_w2; rm -rf "$W2/node_modules"; push_w2; refused "no node_modules" "wt-deps.sh"
reset_w2; rm "$W2/node_modules/.bin/eslint"; push_w2; refused "linter missing" "wt-deps.sh"
for t in lint-staged eslint commitlint; do reset_w2; export BREAK=$t; push_w2; refused "$t fails" "$t found a problem"; unset BREAK; done
reset_w2; export DIRTY=lint-staged; push_w2; refused "formatter rewrote a file" "changed files"; unset DIRTY
# the rebase route has its own exit: it must be checked too
reset_w2; rm -rf "$W2/.husky/_"; push_w2 --rebase-onto "$(git -C "$W2" rev-parse main)"; refused "rebase route without hooks" "HOOKS NOT INSTALLED"

# all checks pass: the script goes on to GitHub, after checking the whole branch (not only the last commit)
reset_w2; git -C "$W2" commit -q --allow-empty -m "fix: second"; push_w2
n=$((n + 1)); [ -f "$CALLS" ] || { echo "FAIL clean branch: never reached gh: $out"; fail=$((fail + 1)); }
n=$((n + 1)); grep -q "^lint-staged .*--diff=origin/main\.\.\.HEAD" "$RAN" 2>/dev/null || { echo "FAIL whole range: $(cat "$RAN" 2>/dev/null)"; fail=$((fail + 1)); }
n=$((n + 1)); grep -q "^eslint .*/apps/api .*src/a\.ts" "$RAN" 2>/dev/null || { echo "FAIL lint from the workspace: $(cat "$RAN" 2>/dev/null)"; fail=$((fail + 1)); }

# a later --base must not empty the checked range (the publish starts from the remote tip, not from --base)
reset_w2; push_w2 --base HEAD
n=$((n + 1)); grep -q "^lint-staged .*--diff=origin/main\.\.\.HEAD" "$RAN" 2>/dev/null || { echo "FAIL --base HEAD: $(cat "$RAN" 2>/dev/null)"; fail=$((fail + 1)); }

# a jq that cannot run, or a package.json that cannot be read, refuses instead of skipping the checks
mkdir -p "$T/nojq"; printf '#!/bin/sh\nexit 127\n' > "$T/nojq/jq"; chmod +x "$T/nojq/jq"
reset_w2; OLDPATH="$PATH"; PATH="$T/nojq:$PATH"; push_w2; PATH="$OLDPATH"; refused "jq broken" "cannot read"
reset_w2; echo '{' > "$W2/package.json"; git -C "$W2" commit -q -am "chore: broken json"; push_w2; refused "package.json unreadable" "cannot read"

# 9. a repo with no repo-level hooksPath and no lint-staged (Chat, foundation) is not held up
reset_w2; git -C "$W2" config --unset core.hooksPath
git -C "$W2" rm -q -r .husky package.json apps/api/eslint.config.mjs commitlint.config.js; git -C "$W2" commit -q -m "chore: plain"
rm -rf "$W2/node_modules" "$W2/.husky"; push_w2
n=$((n + 1)); [ -f "$CALLS" ] || { echo "FAIL plain repo refused: $out"; fail=$((fail + 1)); }

if [ "$fail" -eq 0 ]; then echo "ebda-builder-push tests: $n checks OK"; else echo "$fail of $n FAILED"; exit 1; fi
