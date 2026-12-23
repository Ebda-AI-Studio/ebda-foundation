#!/usr/bin/env bash
# Test for stamp-carry.sh + lib/approval-verdict.sh with a stubbed gh. Run: bash os/ops/tests/stamp-carry.test.sh
# Comments and reviews are built on tests/fixtures/gh-pr-comments.json (real gh output shape), so a check on a field gh does not
# return fails here. STAMP_CARRY_SH overrides the script under test (to prove a case fails on an older copy).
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
  pr) if [ "$2" = "comment" ]; then echo "COMMENT" >> "$D/calls.log"; printf '%s' "${all##*--body }" > "$D/posted.txt"; exit 0; fi
      # second.json / second.fail = what the PR looks like when it is read for the second time
      echo x >> "$D/reads"
      if [ "$(grep -c x "$D/reads")" -gt 1 ]; then [ ! -f "$D/second.fail" ] || exit 1; [ ! -f "$D/second.json" ] || { cat "$D/second.json"; exit 0; }; fi
      # like gh, give only the fields that were asked for
      case "$all" in *reviews*) cat "$D/comments.json" ;; *) jq '{comments}' "$D/comments.json" ;; esac ;;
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
# mk <comments> <files> [compare-status] [reviews]: every item inherits all fields of the real one. Comment i is written at minute i.
mk() {
  jq -n --slurpfile f "$FIX" --argjson c "$1" --argjson r "${4:-[]}" '
    {comments: [$c | to_entries[] | $f[0].comments[0] + {createdAt: "2026-12-20T10:0\(.key):00Z"} + .value],
     reviews: [$r[] | $f[0].reviews[0] + .]}' > "$T/comments.json"
  printf '%s' "$2" > "$T/files.json"; printf '%s' "${3:-ahead}" > "$T/status"; rm -f "$T/calls.log" "$T/compare.raw" "$T"/second.*
}
expect() { # name want(0|1|2) args...
  local name="$1" want="$2"; shift 2; n=$((n + 1)); rm -f "$T/reads"
  out="$(bash "$SUT" "$@" 2>&1)"; rc=$?
  [ "$rc" -eq "$want" ] || bad "$name: rc=$rc want=$want out=$out"
}
no_post() { n=$((n + 1)); [ ! -f "$T/calls.log" ] || bad "$1 posted a comment"; }
DOC='["docs/x.md"]'
A='{"body":"APPROVE aaaaaaaaa"}'
APPR="[$A]"

mk "$APPR" '["apps/web/src/Button.tsx","docs/x.md"]'
expect "plain delta carries (dry run)" 0 7 $NEW
no_post "dry run"
expect "plain delta carries (apply)" 0 --apply 7 $NEW
n=$((n + 1)); [ "$(grep -c COMMENT "$T/calls.log" 2>/dev/null)" = 1 ] || bad "apply posted no comment"
n=$((n + 1)); grep -q "OK o/r#7" "$T/carry.log" || bad "no log line"
# the comment --apply posts must itself be a clean approval (of the new head), or the next carry could never read it
NEXT=cccccccccccccccccccccccccccccccccccccccc
own() { jq -Rs --argjson before "$1" '$before + [{body: .}]' "$T/posted.txt" > "$T/own.json"; mk "$(cat "$T/own.json")" "$DOC"; }
own "[$A]"; OLDSHA=$NEW expect "its own carried comment is a clean approval" 0 7 $NEXT
own '[]'; OLDSHA=$NEW expect "SEC a carried approval with no reviewer's approval behind it refuses" 1 7 $NEXT
# a carry is a machine's comment: it never answers an objection that was written after the reviewer's own approval
own "[$A,{\"body\":\"leak found, do not merge\"}]"; OLDSHA=$NEW expect "SEC an objection just before a carried approval still stops" 1 7 $NEXT

# --- the verdict is read again right before posting ---
changes='[{"author":{"login":"rev1"},"state":"CHANGES_REQUESTED","body":"","includesCreatedEdit":false,"submittedAt":"2026-12-20T11:00:00Z"}]'
mk "$APPR" "$DOC"; jq --argjson r "$changes" '.reviews = $r' "$T/comments.json" > "$T/second.json"
expect "SEC Request changes arriving during the compare refuses" 1 --apply 7 $NEW
no_post "Request changes during the compare"
mk "$APPR" "$DOC"; jq '.comments += [.comments[0] + {body: "wait, a leak", createdAt: "2026-12-20T11:00:00Z"}]' "$T/comments.json" > "$T/second.json"
expect "SEC an objection arriving during the compare refuses" 1 --apply 7 $NEW
no_post "an objection during the compare"
mk "$APPR" "$DOC"; jq '.comments += [.comments[0] + {body: "APPROVE ccccccccc", createdAt: "2026-12-20T11:00:00Z"}]' "$T/comments.json" > "$T/second.json"
expect "SEC an approval of another head arriving during the compare refuses" 1 --apply 7 $NEW
no_post "another approval during the compare"
mk "$APPR" "$DOC"; : > "$T/second.fail"
expect "SEC the second read fails: refused" 1 --apply 7 $NEW
no_post "a failed second read"

# --- no audit line, no carry ---
mk "$APPR" "$DOC"; mkdir -p "$T/logdir"
STAMP_CARRY_LOG="$T/logdir" expect "SEC the audit log cannot be written: refused (dry run)" 1 7 $NEW
n=$((n + 1)); case "$out" in *CARRY-OK*) bad "said CARRY-OK without an audit line: $out" ;; esac
STAMP_CARRY_LOG="$T/logdir" expect "SEC the audit log cannot be written: refused (apply)" 1 --apply 7 $NEW
no_post "an unwritable audit log"

# --- what a clean approval may hold: the line, and typed evidence lines ---
clean() { mk "[{\"body\":\"$1\"}]" "$DOC"; expect "clean approval: $1" 0 7 $NEW; }
clean "APPROVE head=$OLD"
clean "APPROVE @$OLD"
clean 'APPROVE head=aaaaaaaaaaaa\r\n'
clean 'APPROVE head=aaaaaaaaaaaa\n\nEvidence:\n- review: df18deab-reviewer.md s222\n- ci: 11/11\n- session: df18deab-24de-4761-b91b-263d5840b063'
unclear() { mk "[{\"body\":\"$1\"}]" "$DOC"; expect "SEC not a clean approval: $1" 1 7 $NEW; }
unclear 'APPROVE aaaaaaaaa clean'
unclear 'APPROVE aaaaaaaaa once the leak is fixed'
unclear 'APPROVE aaaaaaaaa\n\nDo not merge until the migration is fixed.'
unclear 'APPROVE aaaaaaaaa\n\nWait for the migration first'
unclear 'APPROVE aaaaaaaaa\n\nEvidence:\n- note: do not merge until the migration is fixed'
unclear 'APPROVE aaaaaaaaa\n\nEvidence:\n- review: do not merge'
unclear 'APPROVE aaaaaaaaa\n\nEvidence:\n- ci: 11/11 but the migration is broken'
unclear 'APPROVE aaaaaaaaa\n\nEvidence:\n- ci: 11/11\n\nleak found'
unclear 'APPROVE aaaaaaaaa\nBLOCKER: leaks'
unclear '\nAPPROVE aaaaaaaaa'
unclear 'Note:\nAPPROVE aaaaaaaaa'
unclear 'BLOCKED at aaaaaaaaa: leaks'
unclear 'Do not APPROVE aaaaaaaaa yet'
unclear 'APPROVED? aaaaaaaaa'
unclear 'APPROVE pending, see aaaaaaaaa'
unclear 'Disapprove aaaaaaaaa'
unclear 'looks fine'

# --- risky paths ---
risky() { mk "$APPR" "$2"; expect "$1" 1 --apply 7 $NEW; }
risky "money file in delta refuses" '["apps/web/src/Button.tsx","apps/api/src/lib/order-refunds.ts"]'
risky "migration in delta refuses" '["apps/api/migrations/0001.sql"]'
risky "workflow in delta refuses" '[".github/workflows/ci.yml"]'
risky "auth in delta refuses" '["apps/accounts/src/login.tsx"]'
risky "rename away from a risky path refuses" '[{"filename":"docs/new.md","previous_filename":"apps/api/src/middleware/rbac.ts"}]'
risky "SEC a pricing file refuses" '["apps/api/src/services/order-pricing.ts"]'
risky "SEC the merge gate itself refuses" '["os/ops/merge-gate.sh"]'
risky "SEC a capability file refuses" '["capabilities/catalog.json"]'
risky "SEC a test (a guard's floor) refuses" '["tests/unit/guard-floor.txt"]'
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

# --- who may speak (public repos: anyone can comment) ---
mk '[{"author":{"login":"mallory"},"body":"APPROVE aaaaaaaaa"}]' "$DOC"
expect "SEC untrusted author's APPROVE is refused" 1 --apply 7 $NEW
no_post "untrusted APPROVE"
mk "[$A,{\"author\":{\"login\":\"mallory\"},\"body\":\"APPROVE bbbbbbbbb\"}]" "$DOC"
expect "SEC a later forged APPROVE does not replace the trusted one" 0 7 $NEW
mk "[$A,{\"author\":{\"login\":\"mallory\"},\"body\":\"BLOCK ccccccccc\"}]" "$DOC" ahead '[{"author":{"login":"mallory"},"state":"CHANGES_REQUESTED"}]'
expect "untrusted objections cannot stop a carry" 0 7 $NEW
mk "$APPR" "$DOC"
n=$((n + 1)); out="$(STAMP_TRUSTED='' POLICY_SRC=/nonexistent bash "$SUT" 7 $NEW 2>&1)"; rc=$?
[ "$rc" -eq 1 ] || bad "empty trusted list must refuse (rc=$rc)"

# --- anything trusted at or after the approval that is not itself a clean approval stops the carry ---
after() { mk "[$A,$1]" "$DOC"; expect "SEC later trusted comment refuses: $1" 1 7 $NEW; }
after '{"body":"leak found, do not merge"}'
after '{"body":"hmm, one more look at the cache key"}'
after '{"body":"BLOCK ccccccccc bug"}'
after '{"body":"Approval-Entry: DEC-X quote: \"yes\" head=aaaaaaa"}'
after '{"body":"APPROVE aaaaaaaaa, but wait for the migration"}'
after '{"body":"same second","createdAt":"2026-12-20T10:00:00Z"}'
mk "[{\"body\":\"leak found, do not merge\"},$A]" "$DOC"
expect "an objection before the approval is answered by it" 0 7 $NEW
mk "[{\"body\":\"BLOCK aaaaaaaaa bug\"},$A]" "$DOC"
expect "SEC a BLOCK on the very head that was then approved refuses" 1 7 $NEW
mk "[{\"body\":\"BLOCK ccccccccc bug\"},$A]" "$DOC"
expect "a BLOCK on an older head, then an approval, carries" 0 7 $NEW
mk "[{\"body\":\"APPROVE ccccccccc\"},$A]" "$DOC"
expect "the newest clean approval counts" 0 7 $NEW

# --- formal GitHub reviews ---
rev() { mk "$APPR" "$DOC" ahead "[$2]"; expect "$1" "$3" 7 $NEW; }
rev "SEC Request changes after the approval refuses" '{"state":"CHANGES_REQUESTED","submittedAt":"2026-12-20T11:00:00Z"}' 1
rev "SEC a standing Request changes from before the approval refuses" '{"state":"CHANGES_REQUESTED","submittedAt":"2026-12-20T09:00:00Z"}' 1
rev "SEC a later review comment (inline notes) refuses" '{"state":"COMMENTED","submittedAt":"2026-12-20T11:00:00Z"}' 1
rev "SEC a formal approval with text refuses" '{"state":"APPROVED","body":"after the leak is fixed","submittedAt":"2026-12-20T11:00:00Z"}' 1
rev "SEC a review without a time refuses" '{"state":"PENDING","submittedAt":null}' 1
rev "a plain formal approval does not object" '{"state":"APPROVED","submittedAt":"2026-12-20T11:00:00Z"}' 0
rev "an older review comment is answered by the approval" '{"state":"COMMENTED","submittedAt":"2026-12-20T09:00:00Z"}' 0
mk '[]' "$DOC" ahead '[{"state":"APPROVED","submittedAt":"2026-12-20T11:00:00Z"}]'
expect "SEC a formal approval alone is not the reviewer's verdict" 1 7 $NEW
mk "$APPR" "$DOC"; jq 'del(.reviews)' "$T/comments.json" > "$T/c2.json"; mv "$T/c2.json" "$T/comments.json"
expect "SEC reviews missing from the answer refuses" 1 7 $NEW

# --- a given old sha never skips the verdict lookup ---
mk '[]' "$DOC"
expect "SEC given old sha, nobody approved: refused" 1 --apply 7 $NEW $OLD
no_post "given old sha without an approval"
mk '[{"author":{"login":"mallory"},"body":"APPROVE aaaaaaaaa"}]' "$DOC"
expect "SEC given old sha, untrusted approval: refused" 1 --apply 7 $NEW $OLD
mk "[$A,{\"body\":\"BLOCK aaaaaaaaa bug\"}]" "$DOC"
expect "SEC given old sha, latest verdict BLOCK: refused" 1 --apply 7 $NEW $OLD
no_post "given old sha after a BLOCK"
mk "$APPR" "$DOC"
expect "SEC given old sha that is not the approved one: refused" 1 7 $NEW cccccccccccccccccccccccccccccccccccccccc
expect "given old sha that the trusted APPROVE names carries" 0 7 $NEW $OLD

# --- edited or hidden comments, marked the way gh really marks them ---
n=$((n + 1)); [ "$(jq '[.comments[], .reviews[] | has("lastEditedAt")] | any' "$FIX")" = false ] || bad "fixture must keep the real gh shape (no lastEditedAt)"
mk '[{"body":"APPROVE aaaaaaaaa","includesCreatedEdit":true}]' "$DOC"
expect "SEC an edited APPROVE is refused" 1 7 $NEW
mk "[$A,{\"body\":\"never mind\",\"includesCreatedEdit\":true}]" "$DOC"
expect "SEC a verdict edited away refuses" 1 7 $NEW
mk "[{\"body\":\"do not merge\",\"includesCreatedEdit\":true},$A]" "$DOC"
expect "SEC an older comment edited at an unknown time refuses" 1 7 $NEW
mk "$APPR" "$DOC"; jq 'del(.comments[].includesCreatedEdit)' "$T/comments.json" > "$T/c2.json"; mv "$T/c2.json" "$T/comments.json"
expect "SEC a missing edit marker refuses" 1 7 $NEW
mk '[{"body":"APPROVE aaaaaaaaa","isMinimized":true,"minimizedReason":"outdated"}]' "$DOC"
expect "SEC a hidden APPROVE is refused" 1 7 $NEW

# --- compare answers that prove nothing ---
mk "$APPR" "$DOC" diverged
expect "SEC non-ancestor (diverged) sha is refused" 1 7 $NEW
expect "SEC given old sha, diverged, refused" 1 7 $NEW $OLD
mk "$APPR" "$DOC" behind
expect "SEC behind is refused" 1 7 $NEW
mk "$APPR" "$DOC"; printf '{"status":"ahead"}' > "$T/compare.raw"
expect "SEC a compare without a file list refuses" 1 7 $NEW
mk "$APPR" "$DOC"; jq -n '{status:"ahead", files:[range(300)|{filename:"docs/\(.).md"}]}' > "$T/compare.raw"
expect "SEC a 300-file delta (maybe cut) refuses" 1 7 $NEW
rm -f "$T/compare.raw"

mk "$APPR" "$DOC"
expect "same head refuses" 1 7 $OLD
expect "bad pr is a usage error" 2 abc $NEW
expect "a short new head is a usage error" 2 7 bbbbbbbbb

if [ "$fail" -eq 0 ]; then echo "stamp-carry.test: PASS ($n checks)"; else echo "stamp-carry.test: FAIL ($fail of $n)"; exit 1; fi
