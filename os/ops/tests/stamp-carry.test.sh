#!/usr/bin/env bash
# Test for stamp-carry.sh with a stubbed gh. Run: bash os/ops/tests/stamp-carry.test.sh
# Comments are built on tests/fixtures/gh-pr-comments.json (real gh output shape), so a check on a field gh does not return fails here.
# STAMP_CARRY_SH overrides the script under test (to prove a case fails on an older copy).
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SUT="${STAMP_CARRY_SH:-$HERE/stamp-carry.sh}"
FIX="$HERE/tests/fixtures/gh-pr-comments.json"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
NEW=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
export GH_BIN="$T/gh" STAMP_CARRY_LOG="$T/carry.log" STAMP_REPO=o/r CASE_DIR="$T" OLDSHA="$OLD" STAMP_TRUSTED=rev1
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
D="$CASE_DIR"; all="$*"; prog="${all##*--jq }"
case "$1" in
  pr) if [ "$2" = "comment" ]; then echo "COMMENT" >> "$D/calls.log"; exit 0; fi
      cat "$D/comments.json" ;;
  api) case "$all" in
         */contents/*) [ -f "$D/policy.json" ] || exit 1; cat "$D/policy.json" ;;
         */compare/*) if [ -f "$D/compare.raw" ]; then jq -r "$prog" "$D/compare.raw"; exit $?; fi
                      jq -c --arg st "$(cat "$D/status")" '{status: $st, files: [.[] | if type=="string" then {filename: .} else . end]}' "$D/files.json" | jq -r "$prog" ;;
         */commits/*) echo "$OLDSHA" ;;
       esac ;;
esac
STUB
chmod +x "$T/gh"
fail=0; n=0
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
policy() { printf '%s' '{"money":["^apps/api/src/zz-store-only/"],"auth":["^apps/accounts/src/"]}' > "$T/policy.json"; }
policy
# mk <comments-array-json> <files-array-json> [compare-status]: every comment inherits all fields of the real unedited one
mk() {
  jq -n --slurpfile f "$FIX" --argjson c "$1" '{comments: [$c[] | $f[0].comments[0] + .]}' > "$T/comments.json"
  printf '%s' "$2" > "$T/files.json"; printf '%s' "${3:-ahead}" > "$T/status"; rm -f "$T/calls.log" "$T/compare.raw"
}
expect() { # name want(0|1|2) args...
  local name="$1" want="$2"; shift 2; n=$((n + 1))
  out="$(bash "$SUT" "$@" 2>&1)"; rc=$?
  [ "$rc" -eq "$want" ] || bad "$name: rc=$rc want=$want out=$out"
}
no_post() { n=$((n + 1)); [ ! -f "$T/calls.log" ] || bad "$1 posted a comment"; }
DOC='["docs/x.md"]'
APPR='[{"body":"APPROVE aaaaaaaaa clean"}]'

mk "$APPR" '["apps/web/src/Button.tsx","docs/x.md"]'
expect "plain delta carries (dry run)" 0 7 $NEW
no_post "dry run"
expect "plain delta carries (apply)" 0 --apply 7 $NEW
n=$((n + 1)); [ "$(grep -c COMMENT "$T/calls.log" 2>/dev/null)" = 1 ] || bad "apply posted no comment"
n=$((n + 1)); grep -q "OK o/r#7" "$T/carry.log" || bad "no log line"
mk '[{"body":"APPROVE head=aaaaaaaaaaaa\n\nIndependent review."}]' "$DOC"
expect "the head=<sha> form carries" 0 7 $NEW
mk '[{"body":"APPROVE head=aaaaaaaaaaaa\n\nno blocking defects. Fail-closed behaviour is unchanged.\n\nNon-blocking:\n1. the title overclaims"}]' "$DOC"
expect "a real approval that says 'no blocking defects' carries" 0 7 $NEW
mk '[{"body":"APPROVE (carried) head aaaaaaaaa (full: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa)\n\nApproval at ccccccccc carried forward by stamp-carry.sh"}]' "$DOC"
expect "a carried approval carries again" 0 7 $NEW

mk "$APPR" '["apps/web/src/Button.tsx","apps/api/src/lib/order-refunds.ts"]'
expect "money file in delta refuses" 1 --apply 7 $NEW
mk "$APPR" '["apps/api/migrations/0001.sql"]'
expect "migration in delta refuses" 1 7 $NEW
mk "$APPR" '[".github/workflows/ci.yml"]'
expect "workflow in delta refuses" 1 7 $NEW
mk "$APPR" '["apps/accounts/src/login.tsx"]'
expect "auth in delta refuses" 1 7 $NEW
mk "$APPR" '[{"filename":"docs/new.md","previous_filename":"apps/api/src/middleware/rbac.ts"}]'
expect "rename away from a risky path refuses" 1 7 $NEW
mk "$APPR" '["apps/api/src/services/order-pricing.ts"]'
expect "SEC a pricing file refuses" 1 7 $NEW
mk "$APPR" '["os/ops/merge-gate.sh"]'
expect "SEC the merge gate itself refuses" 1 7 $NEW
no_post "a refused carry"

# --- the store's deploy-change-paths.json is read live and applies too ---
mk "$APPR" '["apps/api/src/zz-store-only/x.ts"]'
expect "SEC a path only the store policy lists refuses" 1 7 $NEW
mk "$APPR" "$DOC"; rm -f "$T/policy.json"
expect "SEC an unreadable store policy refuses" 1 7 $NEW
printf '{"message":"Not Found"}' > "$T/policy.json"
expect "SEC a store policy without money/auth lists refuses" 1 7 $NEW
printf '{"money":["("],"auth":["x"]}' > "$T/policy.json"
expect "SEC a store policy with a broken regex refuses" 1 7 $NEW
policy

# --- SECURITY (public repos: anyone can comment) ---
mk '[{"author":{"login":"mallory"},"body":"APPROVE aaaaaaaaa clean"}]' "$DOC"
expect "SEC untrusted author's APPROVE is refused" 1 --apply 7 $NEW
no_post "untrusted APPROVE"
mk '[{"body":"APPROVE aaaaaaaaa"},{"author":{"login":"mallory"},"body":"APPROVE bbbbbbbbb"}]' "$DOC"
expect "SEC a later forged APPROVE does not replace the trusted one" 0 7 $NEW
mk "$APPR" "$DOC" diverged
expect "SEC non-ancestor (diverged) sha is refused" 1 7 $NEW
mk "$APPR" "$DOC" behind
expect "SEC behind is refused" 1 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa"},{"body":"BLOCK ccccccccc bug"}]' "$DOC"
expect "SEC BLOCK by a trusted author wins" 1 7 $NEW
mk '[{"body":"BLOCK ccccccccc bug"},{"body":"APPROVE aaaaaaaaa"}]' "$DOC"
expect "an APPROVE after a BLOCK carries" 0 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa"},{"author":{"login":"mallory"},"body":"BLOCK ccccccccc"}]' "$DOC"
expect "SEC an untrusted BLOCK is ignored" 0 7 $NEW
mk "$APPR" "$DOC"
n=$((n + 1)); out="$(STAMP_TRUSTED='' POLICY_SRC=/nonexistent bash "$SUT" 7 $NEW 2>&1)"; rc=$?
[ "$rc" -eq 1 ] || bad "empty trusted list must refuse (rc=$rc)"

# --- hole 1: a given old sha never skips the verdict lookup ---
mk '[]' "$DOC"
expect "SEC given old sha, nobody approved: refused" 1 --apply 7 $NEW $OLD
no_post "given old sha without an approval"
mk '[{"author":{"login":"mallory"},"body":"APPROVE aaaaaaaaa"}]' "$DOC"
expect "SEC given old sha, untrusted approval: refused" 1 --apply 7 $NEW $OLD
mk '[{"body":"APPROVE aaaaaaaaa"},{"body":"BLOCK aaaaaaaaa bug"}]' "$DOC"
expect "SEC given old sha, latest verdict BLOCK: refused" 1 --apply 7 $NEW $OLD
no_post "given old sha after a BLOCK"
expect "SEC given old sha, BLOCK, dry run: refused" 1 7 $NEW $OLD
mk "$APPR" "$DOC"
expect "SEC given old sha that is not the approved one: refused" 1 7 $NEW cccccccccccccccccccccccccccccccccccccccc
expect "given old sha that the trusted APPROVE names carries" 0 7 $NEW $OLD
mk "$APPR" "$DOC" diverged
expect "SEC given old sha, diverged, refused" 1 7 $NEW $OLD

# --- hole 2: only a verdict LINE is an approval; every other trusted mention refuses ---
unclear() { mk "[{\"body\":\"APPROVE aaaaaaaaa\"},{\"body\":\"$1\"}]" "$DOC"; expect "SEC not an approval: $1" 1 7 $NEW; }
unclear 'BLOCKED at aaaaaaaaa: leaks'
unclear 'Blocked aaaaaaaaa: leaks'
unclear 'Do not APPROVE aaaaaaaaa yet'
unclear 'I would APPROVE aaaaaaaaa later'
unclear 'APPROVED? aaaaaaaaa'
unclear 'APPROVE pending, see aaaaaaaaa'
unclear 'APPROVE aaaaaaaaa once the leak is fixed'
unclear 'APPROVE aaaaaaaaa\nBLOCKER: leaks'
unclear 'APPROVE aaaaaaaaa\n\n**Blocked** by a leak'
unclear 'APPROVE aaaaaaaaa\n- blocker: leaks'
unclear 'Disapprove aaaaaaaaa'
unclear 'REJECT aaaaaaaaa'

# --- hole 3: edited comments, marked the way gh really marks them ---
n=$((n + 1)); [ "$(jq '[.comments[] | has("lastEditedAt")] | any' "$FIX")" = false ] || bad "fixture must keep the real gh shape (no lastEditedAt)"
mk '[{"body":"APPROVE aaaaaaaaa","includesCreatedEdit":true}]' "$DOC"
expect "SEC an edited APPROVE is refused" 1 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa"},{"body":"BLOCK ccccccccc bug","includesCreatedEdit":true}]' "$DOC"
expect "SEC an edited BLOCK by a trusted author still wins" 1 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa"},{"body":"APPROVE aaaaaaaaa","includesCreatedEdit":true}]' "$DOC"
expect "SEC a later edited APPROVE (maybe a BLOCK before) refuses" 1 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa"},{"body":"never mind","includesCreatedEdit":true}]' "$DOC"
expect "SEC a verdict edited away refuses" 1 7 $NEW
mk "$APPR" "$DOC"; jq 'del(.comments[].includesCreatedEdit)' "$T/comments.json" > "$T/c2.json"; mv "$T/c2.json" "$T/comments.json"
expect "SEC a missing edit marker refuses" 1 7 $NEW

# --- compare answers that prove nothing ---
mk "$APPR" "$DOC"; printf '{"status":"ahead"}' > "$T/compare.raw"
expect "SEC a compare without a file list refuses" 1 7 $NEW
mk "$APPR" "$DOC"; jq -n '{status:"ahead", files:[range(300)|{filename:"docs/\(.).md"}]}' > "$T/compare.raw"
expect "SEC a 300-file delta (maybe cut) refuses" 1 7 $NEW
rm -f "$T/compare.raw"

mk '[{"body":"looks fine"}]' "$DOC"
expect "no APPROVE comment refuses" 1 7 $NEW
mk "$APPR" "$DOC"
expect "same head refuses" 1 7 $OLD
expect "bad pr is a usage error" 2 abc $NEW
expect "a short new head is a usage error" 2 7 bbbbbbbbb

if [ "$fail" -eq 0 ]; then echo "stamp-carry.test: PASS ($n checks)"; else echo "stamp-carry.test: FAIL ($fail of $n)"; exit 1; fi
