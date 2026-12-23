#!/usr/bin/env bash
# ebda-builder-push.sh - publish the current worktree branch as ONE GitHub-signed commit authored by
# ebda-builder[bot] (NO-AI-MERGE-1221), so the owner (or Ember) can approve it natively on GitHub.
# A plain `git push` would be unsigned and authored by the owner, who then cannot approve it.
#
# Use from inside a task worktree, after committing locally as usual (hooks run there):
#   ~/.claude/scripts/ebda-builder-push.sh [--base origin/main]
# - Remote branch missing: it is created at the merge-base with --base (default origin/main).
# - Then every file that differs between the remote branch tip and local HEAD is sent in one
#   createCommitOnBranch call (additions as base64, deletions by path). The headline/body come
#   from the local HEAD commit message.
# - Afterwards the local branch is reset to the signed remote commit (same tree), so the next
#   run diffs from there. Binary files work (base64). Symlinks and submodules are refused.
#
# REBASED branch (REBASE-PUSH-1222): ~/.claude/scripts/ebda-builder-push.sh --rebase-onto <main-tip-sha>
# - Rebase locally onto origin/main first, commit, then run with main's tip sha. One flat signed commit whose parent is
#   <main-tip-sha> and whose tree is local HEAD's tree; the branch ref is moved with force:true, so the PR stays open.
# - Refuses (fails closed) when: branch is main; <sha> is not main's tip per the API; HEAD is not based on <sha>; the PR is
#   in the merge queue or has auto-merge on (constitution 6); the remote tip moved since the fetch (compare-and-swap).
# - Test: bash os/ops/tests/ebda-builder-push.test.sh (in ebda-foundation)
# Needs gitleaks on the machine: with none it refuses (PUSH-GATES-1222).
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "$0")" && pwd)/lib/os-config.sh"
os_config_load
set -euo pipefail
BASE=origin/main
REBASE_ONTO=""
case "${1:-}" in
  --base) BASE="$2" ;;
  --rebase-onto) REBASE_ONTO="${2:?--rebase-onto needs a base sha}" ;;
esac
here="$(cd "$(dirname "$0")" && pwd)"
branch="$(git rev-parse --abbrev-ref HEAD)"
case "$branch" in main|master|HEAD) echo "refusing to publish $branch" >&2; exit 1;; esac
[ -z "$(git status --porcelain)" ] || { echo "commit or drop local changes first" >&2; exit 1; }
remote_url="$(git remote get-url origin)"
repo="$(printf '%s' "$remote_url" | sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##')"
repo="${EBDA_PUSH_REPO:-$repo}" # test hook: the origin is a local bare repo there
owner_allowed="${OS_REPO_SLUG%%/*}" # the bot App is installed on the foundation's own org only
case "$repo" in "$owner_allowed"/*) ;; *) echo "only $owner_allowed repos ($repo)" >&2; exit 1;; esac
GH_WRAPPER="${EBDA_PUSH_GH:-$here/ebda-builder-gh.sh}" # test hook: a stub gh
gh_bot() { bash "$GH_WRAPPER" "$@"; }

git fetch -q origin

# PUSH-CHECKS-1222: nothing is published before the commit checks have run over the WHOLE branch. A worktree made with
# plain `git worktree add` has no .husky/_, so git ran no hook on its commits, and git keeps no record of that: so the
# checks run here on every publish, on both routes. Fails closed; nothing has been sent to GitHub at this point.
refuse() { echo "push refused: $*" >&2; exit 1; }
top="$(git rev-parse --show-toplevel)"
# PUSH-GATES-1222: the two pre-push checks this publisher would otherwise skip (it never runs git push): the secret scan
# and the action pins, over every commit since main. Every repo, both routes. The rules stay the repo's own files
# (.gitleaks.toml, scripts/check-action-pins.sh); a repo with no pin script gets the OS one.
git rev-parse -q --verify "${REBASE_ONTO:-origin/main}^{commit}" >/dev/null || refuse "no ${REBASE_ONTO:-origin/main} to measure the change from"
command -v gitleaks >/dev/null 2>&1 || refuse "gitleaks is not installed (brew install gitleaks)"
leak_config=()
[ -f "$top/.gitleaks.toml" ] && leak_config=(--config "$top/.gitleaks.toml")
# the one scan (merge resolutions included): installed beside this script, or ops/ in the foundation checkout
leak_scan="$here/gitleaks-scan.sh"
[ -f "$leak_scan" ] || leak_scan="$here/../../ops/gitleaks-scan.sh"
(cd "$top" && bash "$leak_scan" "${REBASE_ONTO:-origin/main}..HEAD" ${leak_config[@]+"${leak_config[@]}"}) ||
  refuse "the secret scan failed on ${REBASE_ONTO:-origin/main}..HEAD"
if [ -d "$top/.github" ]; then
  if [ -f "$top/scripts/check-action-pins.sh" ]; then
    (cd "$top" && bash scripts/check-action-pins.sh) || refuse "the action pin check failed"
  else
    bash "$here/pin-actions.sh" --check --repo "$top" || refuse "the action pin check failed"
  fi
fi
bash "$here/hooks-installed-check.sh" "$top" || refuse "git runs no commit checks in this folder"
staged=false
if [ -f "$top/package.json" ]; then
  # an unreadable package.json or a missing jq must refuse, never skip
  staged="$(jq -r 'has("lint-staged")' "$top/package.json")" || refuse "cannot read $top/package.json (is jq installed?)"
fi
if [ "$staged" = true ]; then
  # always from main, never from --base: a later --base (HEAD, the branch itself) would leave nothing to check
  range="${REBASE_ONTO:-origin/main}...HEAD"
  bin="$top/node_modules/.bin"
  need() { [ -x "$bin/$1" ] || refuse "$1 is not installed here. Run: bash \$HOME/.claude/scripts/wt-deps.sh $top"; }
  # format + secret scan: the repo's own lint-staged config, over every file the branch changes
  need lint-staged
  (cd "$top" && "$bin/lint-staged" --diff="$range") || refuse "format or secret scan failed on $range"
  # lint: each changed source file, from the workspace whose eslint config covers it
  lint_list="$(mktemp)"
  git -C "$top" -c core.quotepath=off diff --name-only --diff-filter=ACMR "$range" -- '*.ts' '*.tsx' '*.js' '*.jsx' '*.mjs' |
    while IFS= read -r f; do
      d="$(dirname "$f")"
      while [ "$d" != . ]; do
        if ls "$top/$d"/eslint.config.* >/dev/null 2>&1; then
          case "$f" in "$d"/src/*) printf '%s\t%s\n' "$d" "${f#"$d"/}" ;; esac
          break
        fi
        d="$(dirname "$d")"
      done
    done > "$lint_list"
  for ws in $(cut -f1 "$lint_list" | sort -u); do
    need eslint
    files=()
    while IFS= read -r f; do files[${#files[@]}]="$f"; done < <(awk -F'\t' -v w="$ws" '$1 == w { print $2 }' "$lint_list")
    (cd "$top/$ws" && "$bin/eslint" --pass-on-unpruned-suppressions ${files[@]+"${files[@]}"}) || refuse "lint failed in $ws"
  done
  rm -f "$lint_list"
  # only HEAD's message is published
  if ls "$top"/commitlint.config.* >/dev/null 2>&1; then
    need commitlint
    git log -1 --format=%B HEAD | (cd "$top" && "$bin/commitlint") || refuse "the commit message check failed"
  fi
  [ -z "$(git status --porcelain)" ] || refuse "the checks changed files; commit the fixes and push again"
fi

# --rebase-onto <base-sha> (REBASE-PUSH-1222): publish a REBASED branch without closing its PR. One flat signed commit
# with parent = <base-sha> (must be main's tip per the API) and tree = local HEAD's tree; the ref moves with force:true.
if [ -n "$REBASE_ONTO" ]; then
  rb_die() { echo "rebase refused: $*" >&2; exit 1; }
  # PUSH-TREE-RETRY-1223: GitHub can miss an object it accepted seconds ago (#1672: "Tree SHA does not exist"). Repeat only
  # that call and only for that answer; it moves nothing. Any other error stops at once.
  rb_post() { # <path> <json file> <out file> [gh options]
    local n=1
    until gh_bot api -X POST "$1" --input "$2" "${@:4}" > "$3" 2> "$rbt/err"; do
      cat "$rbt/err" >&2
      if [ "$n" -ge 6 ] || ! grep -hqE 'Object does not exist|Tree SHA does not exist|is not a valid blob' "$3" "$rbt/err"; then return 1; fi
      echo "GitHub does not see the new objects yet, try $n of 5" >&2
      sleep "$(( n * ${EBDA_PUSH_RETRY_MS:-5000} / 1000 ))"; n=$((n + 1))
    done
  }
  git rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null || rb_die "no remote branch $branch to rebase"
  tip="$(git rev-parse "origin/$branch")"
  main_tip="$(gh_bot api "repos/$repo/git/ref/heads/main" --jq .object.sha)" || rb_die "cannot read main tip"
  [ "$main_tip" = "$REBASE_ONTO" ] || rb_die "base $REBASE_ONTO is not main's tip ($main_tip)"
  git merge-base --is-ancestor "$REBASE_ONTO" HEAD || rb_die "local HEAD is not based on $REBASE_ONTO"
  owner="${repo%%/*}"; rname="${repo##*/}"
  held="$(gh_bot api graphql -f owner="$owner" -f name="$rname" -f head="$branch" \
    -f query='query($owner:String!,$name:String!,$head:String!){repository(owner:$owner,name:$name){pullRequests(headRefName:$head,states:OPEN,first:20){nodes{number isInMergeQueue autoMergeRequest{enabledAt} mergeQueueEntry{id}}}}}' \
    --jq '[.data.repository.pullRequests.nodes[] | select(.isInMergeQueue or (.mergeQueueEntry != null) or (.autoMergeRequest != null))] | length')" || rb_die "cannot read the PR queue state"
  [ "$held" = "0" ] || rb_die "the PR for $branch is in the merge queue or has auto-merge on (M04: never touch a queued PR)"
  live="$(gh_bot api "repos/$repo/git/ref/heads/$branch" --jq .object.sha)" || rb_die "cannot read the remote tip"
  [ "$live" = "$tip" ] || rb_die "remote tip moved ($live, expected $tip); fetch and redo the rebase"
  rbt="$(mktemp -d)"; trap 'rm -rf "$rbt"' EXIT
  git diff --name-only -z --diff-filter=ACMR "$REBASE_ONTO" HEAD > "$rbt/add"
  git diff --name-only -z --diff-filter=D "$REBASE_ONTO" HEAD > "$rbt/del"
  git diff -z --name-status --diff-filter=R "$REBASE_ONTO" HEAD | tr '\0' '\n' | awk 'NR%3==2' | tr '\n' '\0' >> "$rbt/del"
  [ -z "$(git diff --name-only --diff-filter=T "$REBASE_ONTO" HEAD)" ] || rb_die "type changes (symlink/submodule) are not supported"
  : > "$rbt/entries"
  while IFS= read -r -d '' p; do
    git show "HEAD:$p" | base64 | tr -d '\n' > "$rbt/b64"
    jq -n --rawfile c "$rbt/b64" '{content:$c,encoding:"base64"}' > "$rbt/blob.json"
    bsha="$(gh_bot api -X POST "repos/$repo/git/blobs" --input "$rbt/blob.json" --jq .sha)" || rb_die "blob upload failed for $p"
    mode="$(git ls-tree HEAD -- "$p" | cut -d' ' -f1)"
    jq -n --arg p "$p" --arg m "${mode:-100644}" --arg s "$bsha" '{path:$p,mode:$m,type:"blob",sha:$s}' >> "$rbt/entries"
  done < "$rbt/add"
  while IFS= read -r -d '' p; do
    jq -n --arg p "$p" '{path:$p,mode:"100644",type:"blob",sha:null}' >> "$rbt/entries"
  done < "$rbt/del"
  base_tree="$(gh_bot api "repos/$repo/git/commits/$REBASE_ONTO" --jq .tree.sha)" || rb_die "cannot read the base tree"
  jq -s --arg b "$base_tree" '{base_tree:$b,tree:.}' "$rbt/entries" > "$rbt/tree.json"
  rb_post "repos/$repo/git/trees" "$rbt/tree.json" "$rbt/tree.out" --jq .sha || rb_die "tree create failed"
  new_tree="$(cat "$rbt/tree.out")"
  [ "$new_tree" = "$(git rev-parse 'HEAD^{tree}')" ] || rb_die "built tree $new_tree differs from local HEAD tree"
  git log -1 --format=%B HEAD > "$rbt/msg"
  jq -n --rawfile m "$rbt/msg" --arg t "$new_tree" --arg p "$REBASE_ONTO" '{message:$m,tree:$t,parents:[$p]}' > "$rbt/commit.json"
  rb_post "repos/$repo/git/commits" "$rbt/commit.json" "$rbt/commit.out" || rb_die "commit create failed"
  oid="$(jq -r .sha "$rbt/commit.out")"
  [ "$(jq -r '.verification.verified' "$rbt/commit.out")" = "true" ] || rb_die "commit $oid is NOT verified; branch NOT moved"
  live="$(gh_bot api "repos/$repo/git/ref/heads/$branch" --jq .object.sha)" || rb_die "cannot re-read the remote tip"
  [ "$live" = "$tip" ] || rb_die "remote tip moved while building ($live); branch NOT moved"
  printf '{"sha":"%s","force":true}' "$oid" > "$rbt/ref.json"
  # PUSH-TREE-RETRY-1223: GitHub can miss the new commit when the branch is moved ("Object does not exist"). Read the tip
  # again before each new try: a branch somebody else moved meanwhile is never overwritten.
  n=1
  until gh_bot api -X PATCH "repos/$repo/git/refs/heads/$branch" --input "$rbt/ref.json" --jq .object.sha > "$rbt/ref.out" 2> "$rbt/err"; do
    cat "$rbt/err" >&2
    { [ "$n" -lt 6 ] && grep -hq 'Object does not exist' "$rbt/ref.out" "$rbt/err"; } || rb_die "ref update failed; branch NOT moved"
    echo "GitHub does not see the new commit yet, try $n of 5" >&2
    sleep "$(( n * ${EBDA_PUSH_RETRY_MS:-5000} / 1000 ))"; n=$((n + 1))
    live="$(gh_bot api "repos/$repo/git/ref/heads/$branch" --jq .object.sha)" || rb_die "cannot re-read the remote tip"
    [ "$live" = "$tip" ] || rb_die "remote tip moved while retrying ($live); branch NOT moved"
  done
  git fetch -q origin
  [ "$(git rev-parse "origin/$branch")" = "$oid" ] || { echo "remote did not move to $oid" >&2; exit 1; }
  git reset -q --hard "$oid"
  echo "published rebased $oid on $branch (parent $REBASE_ONTO, force) as ebda-builder[bot]; local branch reset to it"
  exit 0
fi

if git rev-parse -q --verify "refs/remotes/origin/$branch" >/dev/null; then
  tip="$(git rev-parse "origin/$branch")"
  # PUSH-JOIN-REFUSE-1223: this route publishes the tree on top of the remote tip, so main commits joined locally are lost
  # as history and the PR goes up conflicting (#1806).
  main_at="$(git merge-base HEAD origin/main)" || refuse "cannot compare HEAD with origin/main"
  git merge-base --is-ancestor "$main_at" "$tip" ||
    refuse "local HEAD holds commits of main that $branch does not have. Rebase onto main and publish with --rebase-onto <main sha>"
else
  tip="$(git merge-base HEAD "$BASE")"
  gh_bot api -X POST "repos/$repo/git/refs" -f ref="refs/heads/$branch" -f sha="$tip" --jq .ref >/dev/null
  echo "created $branch at ${tip:0:10} as ebda-builder[bot]"
fi

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
if git diff --quiet "$tip" HEAD; then echo "nothing to publish: remote tip has the same tree"; exit 0; fi
[ -z "$(git diff --name-only --diff-filter=T "$tip" HEAD)" ] || { echo "type changes (symlink/submodule) are not supported" >&2; exit 1; }
git diff --name-only -z --diff-filter=ACMR "$tip" HEAD > "$tmp/add"
git diff --name-only -z --diff-filter=D "$tip" HEAD > "$tmp/del"
git diff --name-only -z --diff-filter=R "$tip" HEAD >/dev/null
# Renames: the old path must be deleted too.
git diff -z --name-status --diff-filter=R "$tip" HEAD | tr '\0' '\n' | awk 'NR%3==2' | tr '\n' '\0' >> "$tmp/del"
git log -1 --format=%s HEAD > "$tmp/headline"
git log -1 --format=%b HEAD > "$tmp/body"

TMP="$tmp" REPO="$repo" BRANCH="$branch" TIP="$tip" node -e '
  const fs = require("fs"), cp = require("child_process"), t = process.env.TMP;
  const list = f => fs.readFileSync(`${t}/${f}`, "utf8").split("\0").filter(Boolean);
  const additions = list("add").map(path => ({ path,
    contents: cp.execFileSync("git", ["show", `HEAD:${path}`], { maxBuffer: 1 << 30 }).toString("base64") }));
  const deletions = [...new Set(list("del"))].map(path => ({ path }));
  const q = { query: "mutation($i:CreateCommitOnBranchInput!){createCommitOnBranch(input:$i){commit{oid}}}",
    variables: { i: { branch: { repositoryNameWithOwner: process.env.REPO, branchName: process.env.BRANCH },
      message: { headline: fs.readFileSync(`${t}/headline`, "utf8").trim(), body: fs.readFileSync(`${t}/body`, "utf8").trim() },
      expectedHeadOid: process.env.TIP, fileChanges: { additions, deletions } } } };
  fs.writeFileSync(`${t}/req.json`, JSON.stringify(q));
  console.error(`publishing ${additions.length} changed and ${deletions.length} deleted file(s)`);'
req_bytes=$(wc -c < "$tmp/req.json" | tr -d ' ')
# GraphQL createCommitOnBranch fails on big payloads (~>1.5 MB, e.g. the 0.8 MB admin en/ar.json files:
# "unexpected end of JSON input", seen 2026-12-21 on #1590/#1636). Large pushes go through the REST Git
# Data API one blob per request; the branch ref moves ONLY if GitHub marks the new commit verified,
# so NO-AI-MERGE-1221 provenance (signed bot commit) is kept or nothing moves.
if [ "${EBDA_PUSH_FORCE_REST:-0}" != "1" ] && [ "$req_bytes" -lt 1000000 ]; then
  oid="$(gh_bot api graphql --input "$tmp/req.json" --jq .data.createCommitOnBranch.commit.oid)"
else
  echo "payload ${req_bytes} B: using the REST Git Data API (blob per file)" >&2
  oid="$(TMP="$tmp" REPO="$repo" BRANCH="$branch" TIP="$tip" GHB="$GH_WRAPPER" node -e '
    const fs = require("fs"), cp = require("child_process"), t = process.env.TMP, repo = process.env.REPO;
    const gh = (args, body) => { const f = `${t}/b.json`; if (body) fs.writeFileSync(f, JSON.stringify(body));
      const out = cp.execFileSync("bash", [process.env.GHB, "api", ...args, ...(body ? ["--input", f] : [])], { maxBuffer: 1 << 30 });
      return JSON.parse(out.toString()); };
    const q = JSON.parse(fs.readFileSync(`${t}/req.json`, "utf8")).variables.i;
    const mode = p => (cp.execFileSync("git", ["ls-tree", "HEAD", "--", p]).toString().split(" ")[0] || "100644");
    // PUSH-KNOWN-BLOBS-1223: a branch joined with main differs from its old tip by every file main changed, and GitHub
    // already holds those files. Only content that is not on origin/main is uploaded; the rest goes in by its git sha.
    // A sha GitHub does not know makes the tree call fail, and the published tree is compared with HEAD below.
    let known = new Set();
    try { known = new Set(cp.execFileSync("git", ["ls-tree", "-r", "origin/main"], { maxBuffer: 1 << 30 }).toString()
      .split("\n").map(l => l.split(/\s+/)[2]).filter(Boolean)); } catch { /* no origin/main: upload everything */ }
    let sent = 0;
    const blob = a => {
      const local = cp.execFileSync("git", ["rev-parse", `HEAD:${a.path}`]).toString().trim();
      if (known.has(local)) return local;
      sent += 1;
      const sha = gh(["-X", "POST", `repos/${repo}/git/blobs`], { content: a.contents, encoding: "base64" }).sha;
      if (sha !== local) { console.error(`blob ${a.path} arrived as ${sha}, expected ${local}; branch NOT moved`); process.exit(3); }
      return sha; };
    const tree = q.fileChanges.additions.map(a => ({ path: a.path, mode: mode(a.path), type: "blob", sha: blob(a) }));
    console.error(`uploaded ${sent} file(s), ${tree.length - sent} already on main`);
    for (const d of q.fileChanges.deletions) tree.push({ path: d.path, mode: "100644", type: "blob", sha: null });
    const baseTree = gh([`repos/${repo}/git/commits/${process.env.TIP}`]).tree.sha;
    // PUSH-TREE-RETRY-1223: GitHub can refuse a blob it accepted seconds ago ("tree.sha ... is not a valid blob"; #1806 lost a
    // 20 minute upload to it). Send that blob again, wait, and repeat this call only: it moves nothing. Other errors stop at once.
    let newTree;
    for (let n = 1; !newTree; n += 1) {
      try { newTree = gh(["-X", "POST", `repos/${repo}/git/trees`], { base_tree: baseTree, tree }).sha; }
      catch (e) {
        const said = `${e.stdout || ""}${e.stderr || ""}`, lost = (/tree\.sha ([0-9a-f]{40}) is not a valid blob/.exec(said) || [])[1];
        const a = lost && q.fileChanges.additions.find((x, i) => tree[i].sha === lost);
        if (!a || n >= 6) { console.error(said.slice(0, 400)); throw new Error("tree call refused; branch NOT moved"); }
        console.error(`GitHub does not see ${a.path} yet, try ${n} of 5`);
        const sha = gh(["-X", "POST", `repos/${repo}/git/blobs`], { content: a.contents, encoding: "base64" }).sha;
        if (sha !== lost) throw new Error(`blob ${a.path} arrived as ${sha}; branch NOT moved`);
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, n * Number(process.env.EBDA_PUSH_RETRY_MS || 5000));
      }
    }
    const msg = [q.message.headline, q.message.body].filter(Boolean).join("\n\n");
    // PUSH-TREE-RETRY-1223: the same for the commit; a refused call made nothing.
    let c;
    for (let n = 1; !c; n += 1) {
      try { c = gh(["-X", "POST", `repos/${repo}/git/commits`], { message: msg, tree: newTree, parents: [process.env.TIP] }); }
      catch (e) {
        const said = `${e.stdout || ""}${e.stderr || ""}`;
        if (!/Object does not exist|Tree SHA does not exist/.test(said) || n >= 6) { console.error(said.slice(0, 400)); throw new Error("commit refused; branch NOT moved"); }
        console.error(`GitHub does not see the new tree yet, try ${n} of 5`);
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, n * Number(process.env.EBDA_PUSH_RETRY_MS || 5000));
      }
    }
    if (!c.verification || c.verification.verified !== true) {
      console.error(`REST commit ${c.sha} is NOT verified (${c.verification && c.verification.reason}); branch NOT moved`); process.exit(3); }
    // PUSH-TREE-RETRY-1223: the same for the branch move; force is off, so a moved branch is refused, never overwritten.
    for (let n = 1; ; n += 1) {
      try { gh(["-X", "PATCH", `repos/${repo}/git/refs/heads/${process.env.BRANCH}`], { sha: c.sha, force: false }); break; }
      catch (e) {
        const said = `${e.stdout || ""}${e.stderr || ""}`;
        if (!/Object does not exist/.test(said) || n >= 6) { console.error(said.slice(0, 400)); throw new Error("ref update refused; branch NOT moved"); }
        console.error(`GitHub does not see the new commit yet, try ${n} of 5`);
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, n * Number(process.env.EBDA_PUSH_RETRY_MS || 5000));
      }
    }
    process.stdout.write(c.sha);')"
fi
git fetch -q origin
[ "$(git rev-parse "origin/$branch")" = "$oid" ] || { echo "remote did not move to $oid" >&2; exit 1; }
git diff --quiet "$oid" HEAD || { echo "signed commit tree differs from local HEAD; NOT resetting" >&2; exit 1; }
git reset -q --hard "$oid"
echo "published $oid on $branch as ebda-builder[bot] (signed by GitHub); local branch reset to it"
