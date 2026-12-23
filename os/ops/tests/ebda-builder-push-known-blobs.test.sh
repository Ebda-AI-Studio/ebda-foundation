#!/usr/bin/env bash
# PUSH-KNOWN-BLOBS-1223: on the REST route only content that is not on origin/main is uploaded, and a wrong answer never moves the branch.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export BARE="$T/o.git" LOCAL="$T/w" D="$T/s" EBDA_PUSH_REPO=Ebda-AI-Studio/test EBDA_PUSH_GH="$T/gh" EBDA_PUSH_FORCE_REST=1 BRANCH=fix/x; mkdir -p "$D"
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
all="$*"; f="$(printf '%s' "$all" | sed -nE 's/.*--input ([^ ]+).*/\1/p')"
for k in commits refs; do # $D/late-<commits|refs>: so many times first, GitHub does not know the object
  case "$all" in *"-X POST"*"/git/$k "*|*"-X PATCH"*"/git/$k/heads/"*)
    echo x >> "$D/calls-$k"
    if [ -f "$D/late-$k" ] && [ "$(wc -l < "$D/calls-$k")" -le "$(cat "$D/late-$k")" ]; then echo "gh: $(cat "$D/said") (HTTP 422)" >&2; exit 1; fi ;;
  esac
done
case "$all" in
  *"/git/blobs"*) echo x >> "$D/blobs"; s="$(jq -r .content "$f" | base64 -d | git -C "$BARE" hash-object -w --stdin)"; [ -f "$D/lie" ] && s=1111111111111111111111111111111111111111; printf '{"sha":"%s"}' "$s" ;;
  *"-X POST"*"/git/trees"*) echo x >> "$D/trees"; if [ -f "$D/lag" ] && [ "$(wc -l < "$D/trees")" -le "$(cat "$D/lag")" ]; then
      printf '{"message":"tree.sha %s is not a valid blob"}' "$(jq -r '.tree[] | select(.path=="f.txt") | .sha' "$f")"; echo "gh: HTTP 422" >&2; exit 1; fi
    [ -f "$D/down" ] && { echo "gh: Bad credentials (HTTP 401)" >&2; exit 1; }
    export GIT_INDEX_FILE="$D/idx"; rm -f "$D/idx"; git -C "$BARE" read-tree "$(jq -r .base_tree "$f")"
    jq -r '.tree[] | "\(.mode) \(.sha // "0000000000000000000000000000000000000000")\t\(.path)"' "$f" | sed 's/^100644 0000000000000000000000000000000000000000/0 0000000000000000000000000000000000000000/' | git -C "$BARE" update-index --index-info; printf '{"sha":"%s"}' "$(git -C "$BARE" write-tree)" ;;
  *"-X POST"*"/git/commits"*) printf '{"sha":"%s","verification":{"verified":true}}' "$(git -C "$BARE" commit-tree "$(jq -r .tree "$f")" -p "$(jq -r '.parents[0]' "$f")" -m s)" ;;
  *"-X PATCH"*) touch "$D/moved"; git -C "$BARE" update-ref "refs/heads/$BRANCH" "$(jq -r .sha "$f")"; echo '{}' ;;
  *"/git/commits/"*) printf '{"tree":{"sha":"%s"}}' "$(git -C "$BARE" rev-parse "$(printf '%s' "$all" | sed -E 's/.*commits\/([0-9a-f]+).*/\1/')^{tree}")" ;;
  *) echo "stub: $all" >&2; exit 9 ;;
esac
STUB
chmod +x "$T/gh"
# stub gitleaks (the CI runner has none): the secret scan gate has its own cases in ebda-builder-push.test.sh
mkdir -p "$T/bin"; printf '#!/bin/sh\necho "1 commits scanned." >&2\n' > "$T/bin/gitleaks"; chmod +x "$T/bin/gitleaks"; export PATH="$T/bin:$PATH"
git init -q --bare "$BARE"; git init -q -b main "$LOCAL"; cd "$LOCAL" || exit 1; git remote add origin "$BARE"
echo a > a.txt; echo gone > gone.txt; git add .; git commit -qm base; git push -q origin main
git checkout -qb "$BRANCH"; echo f > f.txt; git add .; git commit -qm f; git push -q origin "$BRANCH"
git checkout -q main; for i in 1 2 3 4 5 6 7 8 9; do echo "m$i" > "m $i.txt"; done; echo a2 > a.txt; git rm -q gone.txt; git add .; git commit -qm m; git push -q origin main
git checkout -q "$BRANCH"
# PUSH-JOIN-REFUSE-1223: a local join with main is refused on this route (a flat commit cannot carry it)
H1="$(git rev-parse HEAD)"; git merge -q main -m join
out="$(bash "$HERE/../ebda-builder-push.sh" 2>&1)"; rc=$?
case "$rc:$out" in 0:*) echo "FAIL a joined branch was published"; exit 1 ;; *--rebase-onto*) echo "ok   a joined branch is refused" ;; *) echo "FAIL joined branch: $out"; exit 1 ;; esac
# main's files without its history: what the known-blobs rule is for
git reset -q --hard "$H1"; git checkout -q main -- .; git rm -q gone.txt; echo new > "new é.txt"; printf '\000\001' > bin; echo f2 > f.txt; git add .; git commit -qm change
WANT="$(git rev-parse 'HEAD^{tree}')"; HEAD0="$(git rev-parse HEAD)"; TIP="$(git rev-parse "origin/$BRANCH")"; bad=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got $2, want $3"; bad=1; fi; }
touch "$D/lie"; bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; ok "a wrong blob answer refuses" "$([ $? -ne 0 ] && echo yes)" yes
ok "and the branch did not move" "$(git -C "$BARE" rev-parse "$BRANCH") $([ -e "$D/moved" ] && echo moved)" "$TIP "
rm -f "$D/lie" "$D/blobs"; git reset -q --hard "$HEAD0"
bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; ok "push works" "$?" 0; [ "$bad" = 0 ] || cat "$D/out"
ok "published tree = local tree" "$(git -C "$BARE" rev-parse "$BRANCH^{tree}")" "$WANT"
ok "only the 3 new files were uploaded" "$(wc -l < "$D/blobs" | tr -d ' ')" "${WANT_BLOBS:-3}"
# PUSH-TREE-RETRY-1223
export EBDA_PUSH_RETRY_MS=1
again() { git -C "$BARE" update-ref "refs/heads/$BRANCH" "$TIP"; git fetch -q origin; git reset -q --hard "$HEAD0"; rm -f "$D/trees" "$D/blobs" "$D/moved" "$D/lag" "$D/down"; }
again; echo 2 > "$D/lag"; bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; ok "a blob GitHub does not see yet: tried again, works" "$?" 0
ok "same tree after the retries" "$(git -C "$BARE" rev-parse "$BRANCH^{tree}")" "$WANT"; ok "three tree calls" "$(wc -l < "$D/trees" | tr -d ' ')" 3
again; echo 99 > "$D/lag"; bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; ok "never seen: refuses" "$([ $? -ne 0 ] && echo yes)" yes
ok "after 6 calls, branch not moved" "$(wc -l < "$D/trees" | tr -d ' ') $(git -C "$BARE" rev-parse "$BRANCH")" "6 $TIP"
again; touch "$D/down"; bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; ok "another error: refuses at once" "$([ $? -ne 0 ] && echo yes) $(wc -l < "$D/trees" | tr -d ' ')" "yes 1"
for k in commits refs; do
  late() { again; rm -f "$D"/calls-* "$D"/late-*; echo "$1" > "$D/late-$k"; echo "$2" > "$D/said"; bash "$HERE/../ebda-builder-push.sh" > "$D/out" 2>&1; rc=$?; calls="$(wc -l < "$D/calls-$k" | tr -d ' ')"; }
  late 2 "Object does not exist"; ok "$k: not seen yet, tried again, works" "$rc $calls $(git -C "$BARE" rev-parse "$BRANCH^{tree}")" "0 3 $WANT"
  late 99 "Object does not exist"; ok "$k: never seen, 6 calls, branch not moved" "$([ "$rc" -ne 0 ] && echo no) $calls $(git -C "$BARE" rev-parse "$BRANCH")" "no 6 $TIP"
  late 99 "Update is not a fast forward"; ok "$k: another error stops at once" "$([ "$rc" -ne 0 ] && echo no) $calls $(git -C "$BARE" rev-parse "$BRANCH")" "no 1 $TIP"
done
exit "$bad"
