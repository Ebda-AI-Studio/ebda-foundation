#!/usr/bin/env bash
# Canon guards inside merge-gate.sh itself (M02 red main; D05-002 review separation is added to the same block).
# Runs BOTH copies (ops/merge-gate.sh = the vendored source, os/ops/merge-gate.sh = the OS install) against faked gh output, --dry-run, no network.
# Usage: bash os/tests/merge-gate-canon.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T/home"; mkdir -p "$HOME/.claude/handoff"
SHA=aaaaaaa1bbbbbbb2
cat > "$T/view.json" <<J
{"state":"OPEN","headRefOid":"$SHA","mergeable":"MERGEABLE","statusCheckRollup":[{"__typename":"CheckRun","name":"Gate","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-30T08:00:00Z","completedAt":"2026-11-30T08:01:00Z"}]}
J
mkdir -p "$HOME/.claude"; echo 'review.trusted=voidengineer-911   # comment' > "$HOME/.claude/CLAUDE.md"
st() { # st <file> [state|description|login ...]: a commit-status list, newest first
  local f="$1" row s d l; shift
  for row in "$@"; do IFS='|' read -r s d l <<<"$row"; jq -n --arg s "$s" --arg d "$d" --arg l "${l:-voidengineer-911}" '{context:"controller/review",state:$s,description:$d,creator:{login:$l}}'; done | jq -s . > "$f"
}
st "$T/st-ok" 'success|session=REVIEWER'
run_label() { # run_label <script> <labels-file> <main-runs-json|-> [extra env...]
  local script="$1" labels="$2" runs="$3"; shift 3
  env MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-ok" "$@" MERGE_GATE_VIEW_CMD="cat $T/view.json" MERGE_GATE_REQUIRED_JSON='["Gate"]' MERGE_GATE_LABELS_CMD="cat $labels" \
    ${runs:+MERGE_GATE_MAIN_RUNS_CMD="$runs"} MERGE_GATE_MAX_TICKS=2 \
    bash "$script" 7 "$SHA" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 --dry-run 2>&1
}
: > "$T/labels-none"; echo fixes-main-red > "$T/labels-fix"; printf 'feature\nfixes-main-red\n' > "$T/labels-fix2"
echo '[{"workflowName":"CI","conclusion":"failure","headSha":"deadbeefcafe","createdAt":"2026-11-30T07:00:00Z"},{"workflowName":"CI","conclusion":"success","headSha":"0ldgreen0000","createdAt":"2026-11-29T07:00:00Z"}]' > "$T/main-red.json"
echo '[{"workflowName":"CI","conclusion":"success","headSha":"greengreen00","createdAt":"2026-11-30T07:00:00Z"},{"workflowName":"CI","conclusion":"failure","headSha":"0ldred000000","createdAt":"2026-11-29T07:00:00Z"}]' > "$T/main-green.json"
echo '[{"workflowName":"Nightly","conclusion":"failure","headSha":"nightly00000","createdAt":"2026-11-30T07:00:00Z"}]' > "$T/main-other.json"
echo '[{"workflowName":"CI","conclusion":"cancelled","headSha":"cancelled0000","createdAt":"2026-11-30T09:00:00Z"},{"workflowName":"CI","conclusion":"success","headSha":"greengreen00","createdAt":"2026-11-30T07:00:00Z"}]' > "$T/main-cancel.json"

for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "main is red" <<<"$out" && grep -q "fixes-main-red" <<<"$out" && ok "$n: red main refuses a normal PR (exit 1)" || no "$n: red main did not refuse (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-fix" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 0 ] && grep -q "DRY RUN, would merge" <<<"$out" && ok "$n: fixes-main-red PR passes on red main" || no "$n: fixes-main-red refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-fix2" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: fixes-main-red among several labels passes" || no "$n: multi-label fixes-main-red refused (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: green main (older red run ignored) merges" || no "$n: green main refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-cancel.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a newer CANCELLED run is not red" || no "$n: cancelled run read as red (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-other.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: another workflow's failure is not main-red (only the CI workflow counts)" || no "$n: foreign workflow blocked (rc=$rc)"
  out="$(run_label "$script" "$T/labels-none" "false")"; rc=$?
  [ "$rc" = 2 ] && grep -q "fails closed" <<<"$out" && ok "$n: unreadable main runs wait, then give up (exit 2, nothing merged)" || no "$n: unreadable main did not fail closed (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-red.json" MERGE_GATE_MAIN_WORKFLOW=none)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: MERGE_GATE_MAIN_WORKFLOW=none disables the check" || no "$n: none did not disable (rc=$rc)"
done
# ---- an OPEN main-red issue (scheduled full lane is not a push run) makes main red even when the newest push CI run is green
echo '[{"number":1427,"title":"CI full lane is red on main","labels":[{"name":"ci-main-red"}]}]' > "$T/issue-label.json"
echo '[{"number":9,"title":"CI full lane is red on main","labels":[]}]' > "$T/issue-title.json"
echo '[{"number":5,"title":"unrelated bug","labels":[{"name":"bug"}]}]' > "$T/issue-other.json"
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="cat $T/issue-label.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "open main-red issue #1427" <<<"$out" && grep -q "fixes-main-red" <<<"$out" && grep -qF "gh workflow run ci.yml --repo Acme/widget --ref main -f mutation=true" <<<"$out" && ok "$n: open ci-main-red issue + green push run refuses a normal PR and prints the unblock command" || no "$n: open main-red issue did not refuse (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="cat $T/issue-title.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "#9" <<<"$out" && ok "$n: an open issue titled 'red on main' (no label) refuses too" || no "$n: title match did not refuse (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-fix" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="cat $T/issue-label.json")"; rc=$?
  [ "$rc" = 0 ] && grep -q "DRY RUN, would merge" <<<"$out" && ok "$n: fixes-main-red PR still merges with the issue open" || no "$n: fix PR refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="cat $T/issue-other.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: an unrelated open issue does not block" || no "$n: unrelated issue blocked (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="echo '[]'")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: no open issue + green push run merges" || no "$n: clean main refused (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="false")"; rc=$?
  [ "$rc" = 1 ] && grep -q "lookup failed; fails closed" <<<"$out" && ok "$n: an erroring issue lookup refuses (fail closed, says so)" || no "$n: lookup error did not refuse (rc=$rc): $out"
  t0=$SECONDS; out="$(run_label "$script" "$T/labels-none" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="sleep 30" MERGE_GATE_LOOKUP_TIMEOUT_S=1)"; rc=$?
  [ "$rc" = 1 ] && [ $((SECONDS - t0)) -lt 15 ] && grep -q "lookup failed; fails closed" <<<"$out" && ok "$n: a HUNG issue lookup is cut off by the timeout and refuses (fail closed), never stalls" || no "$n: hung lookup not bounded (rc=$rc, $((SECONDS - t0))s): $out"
  out="$(run_label "$script" "$T/labels-fix" "cat $T/main-green.json" MERGE_GATE_MAIN_ISSUES_CMD="false")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: fixes-main-red PR is not blocked by a failing issue lookup" || no "$n: fix PR blocked by lookup error (rc=$rc)"
done
# ---- the old red-main label is accepted nowhere
echo fixes-main > "$T/labels-old"
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run_label "$script" "$T/labels-old" "cat $T/main-red.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "fixes-main-red" <<<"$out" && ok "$n: the old label fixes-main does NOT pass a red main" || no "$n: old label accepted (rc=$rc): $out"
done
# ---- D05-002: needs-ahmad (label + Approval-Entry comment), narrowed sensitive paths, reviewer != author, fail closed
printf 'src/ui/Button.tsx\ndocs/readme.md\n' > "$T/files-ui"
printf 'src/ui/Button.tsx\nsrc/payments/refund.ts\n' > "$T/files-money"
printf 'apps/api/auth/session.ts\n' > "$T/files-auth"
printf 'src/design/tokens.ts\nsrc/auth-ui-copy.md\n' > "$T/files-benign"
printf 'src/payments/refund.test.ts\ntests/payments/x.ts\ntest/auth/y.ts\ndocs/auth/guide.md\nfixtures/payments/a.json\napps/api/auth/README.md\n' > "$T/files-excluded"
printf 'packages/db/migrations/0042_add_col.sql\n' > "$T/files-mig"
printf 'packages/db/migrations/0042_add_col.sql\n' > "$T/files-mig2"
cat > "$T/diff-additive" <<'D'
diff --git a/packages/db/migrations/0042_add_col.sql b/packages/db/migrations/0042_add_col.sql
--- /dev/null
+++ b/packages/db/migrations/0042_add_col.sql
@@ -0,0 +1,3 @@
+ALTER TABLE orders ADD COLUMN note TEXT;
+CREATE TABLE audit_x (id INTEGER PRIMARY KEY);
+CREATE INDEX idx_orders_note ON orders(note);
D
for kw in "DROP TABLE orders" "ALTER TABLE orders RENAME TO orders_old" "TRUNCATE orders"; do
  n2="$(echo "$kw" | tr -c 'A-Za-z\n' '_')"
  printf 'diff --git a/packages/db/migrations/0042_add_col.sql b/packages/db/migrations/0042_add_col.sql\n--- /dev/null\n+++ b/packages/db/migrations/0042_add_col.sql\n@@ -0,0 +1,2 @@\n+ALTER TABLE orders ADD COLUMN note TEXT;\n+%s;\n' "$kw" > "$T/diff-$n2"
done
printf 'src/payments/docs/helper.ts\n' > "$T/files-nested-docs"
printf 'apps/api/auth/mocks/token.ts\n' > "$T/files-nested-mocks"
printf 'apps/api/tests/payments/x.ts\n' > "$T/files-pkg-tests"
printf 'apps/marketing/public/logos/paymob.webp\napps/marketing/public/logos/kashier.webp\napps/marketing/public/logos/instapay.webp\n' > "$T/files-logos"
printf 'apps/marketing/src/assets/payments/card.svg\napps/web/public/fonts/checkout.woff2\napps/web/public/payments/receipt.png\n' > "$T/files-static"
printf 'apps/web/public/payments/sw.ts\napps/web/public/paymob/init.js\nsrc/payments/paymob.ts\nwrangler.toml\n' > "$T/files-public-code"
printf 'src/payments/paymob.ts\n' > "$T/files-real-pay"
printf '%s\n' 'apps/api/public/payments/pay.go' > "$T/files-pub-go"
printf '%s\n' 'apps/web/public/payments/wrangler.toml' > "$T/files-pub-toml"
printf '%s\n' 'db/public/payments.json' > "$T/files-pub-json-mig"
printf '%s\n' 'supabase/migrations/public/x.sql' > "$T/files-pub-supa"
printf '%s\n' 'migrations/public/0003.sql' > "$T/files-pub-mig"
printf '%s\n' 'drizzle/public/0002.sql' > "$T/files-pub-drizzle"
printf '%s\n' 'db/public/0001_drop_users.sql' > "$T/files-pub-sql"
printf '%s\n' 'src/payments/public/refund.py' > "$T/files-pub-py"
printf '%s\n' 'public/payments/Pay.vue' > "$T/files-pub-vue"
printf '%s\n' 'public/auth/login.cts' > "$T/files-pub-cts"
printf 'apps/web/public/payments/robots.txt\napps/web/public/payments/site.webmanifest\napps/web/public/payments/menu.json\napps/web/public/payments/guide.PDF\napps/web/public/payments/logo.SVG\napps/web/public/payments/promo.mp4\napps/web/public/checkout/a.eot\n' > "$T/files-public-static"
mkd() { # mkd <file> <header-lines...> -- builds a one-file diff for the migration
  local f="$1"; shift; printf 'diff --git a/packages/db/migrations/0042_add_col.sql b/packages/db/migrations/0042_add_col.sql\n' > "$f"; printf '%s\n' "$@" >> "$f"
}
mkd "$T/diff-only-removed" '--- a/packages/db/migrations/0042_add_col.sql' '+++ b/packages/db/migrations/0042_add_col.sql' '@@ -1,2 +0,0 @@' '-ALTER TABLE orders ADD COLUMN note TEXT;'
mkd "$T/diff-deleted" 'deleted file mode 100644' '--- a/packages/db/migrations/0042_add_col.sql' '+++ /dev/null' '@@ -1 +0,0 @@' '-ALTER TABLE orders ADD COLUMN note TEXT;'
mkd "$T/diff-renamed" 'similarity index 100%' 'rename from packages/db/migrations/0041_x.sql' 'rename to packages/db/migrations/0042_add_col.sql'
mkd "$T/diff-delete-nowhere" '+++ b/packages/db/migrations/0042_add_col.sql' '@@ -0,0 +1,2 @@' '+ALTER TABLE orders ADD COLUMN note TEXT;' '+DELETE FROM orders;'
mkd "$T/diff-update-nowhere" '+++ b/packages/db/migrations/0042_add_col.sql' '@@ -0,0 +1,2 @@' '+UPDATE orders' '+SET note = 1;'
mkd "$T/diff-with-where" '+++ b/packages/db/migrations/0042_add_col.sql' '@@ -0,0 +1,3 @@' '+ALTER TABLE orders ADD COLUMN note TEXT;' "+UPDATE orders SET note = 'x' WHERE id = 1;" '+DELETE FROM orders WHERE id = 2;'
echo needs-ahmad > "$T/labels-na"; printf 'fixes-main-red\nhotfix\n' > "$T/labels-bypass"; printf 'needs-ahmad\nfixes-main-red\n' > "$T/labels-na-fix"
printf 'feat: x\n\nCo-Authored-By: C <a@b>\nClaude-Session: https://claude.ai/code/session_AUTHOR1\n' > "$T/msg-author"
printf 'feat: x\n\nno trailer here\n' > "$T/msg-none"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: REG-1234 quote: \"ship the refund fix\" head=aaaaaaa"}]' > "$T/cm-ok"
echo '[{"login":"voidengineer-911","body":"Reviewed the diff.\nApproval-Entry: REG-1234 quote: \"ship the refund fix\" head=aaaaaaa\nthanks"}]' > "$T/cm-multiline"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: REG-1234 quote: \"ship the refund fix\" head=bbbbbbb"}]' > "$T/cm-old-head"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: REG-1234 quote: \"ship the refund fix\""}]' > "$T/cm-no-head"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: REG-1234 quote: \"go now ok\" head=aaaaaaa"}]' > "$T/cm-short-quote"
echo '[{"login":"voidengineer-911","body":"please note: Approval-Entry: REG-1234 quote: \"ship the refund fix\" head=aaaaaaa"}]' > "$T/cm-unanchored"
echo '[{"login":"someone-else","body":"Approval-Entry: REG-1234 quote: \"ship the refund fix\" head=aaaaaaa"}]' > "$T/cm-wrong-login"
echo '[{"login":"voidengineer-911","body":"looks good, approved"}]' > "$T/cm-no-format"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: REG-1234 quote: \"\" head=aaaaaaa"}]' > "$T/cm-empty-quote"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: NOTE-9 quote: \"ship the refund fix\" head=aaaaaaa"}]' > "$T/cm-bad-id"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: STAMP-RULINGS-1 quote: \"Rulings stand in\" head=aaaaaaa"}]' > "$T/cm-ruling"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: RULING-OPSDIR-2 quote: \"Rulings stand in\" head=aaaaaaa"}]' > "$T/cm-ruling2"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: default quote: \"agent default no ruling\" head=aaaaaaa"}]' > "$T/cm-default"
echo '[{"login":"voidengineer-911","body":"Approval-Entry: AGENT-DEFAULT-1 quote: \"agent default allowed\" head=aaaaaaa"}]' > "$T/cm-agent-id"
echo '[]' > "$T/cm-none"
sg() { # sg <script> <labels> <files> <author-msg> <review-description|''|-> [comments-file] [diff-file] [extra env...]; '' = an approval by another session, - = no artifact
  local script="$1" labels="$2" files="$3" amsg="$4" rev="$5" cm="${6:-$T/cm-none}" df="${7:-/dev/null}"; shift 7 2>/dev/null || shift $#
  case "$rev" in -) echo '[]' > "$T/st-sg" ;; "") cp "$T/st-ok" "$T/st-sg" ;; *) st "$T/st-sg" "success|$rev" ;; esac
  run_label "$script" "$labels" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $files" MERGE_GATE_AUTHOR_SESSION_CMD="cat $amsg" \
    MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-sg" MERGE_GATE_COMMENTS_CMD="cat $cm" MERGE_GATE_DIFF_CMD="cat $df" "$@"
}
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  # --- reviewer != author
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" 'session=session_AUTHOR1 verdict=pass')"; rc=$?
  [ "$rc" = 1 ] && grep -q "is the author session" <<<"$out" && ok "$n: reviewer session == Claude-Session trailer: refused (exit 1)" || no "$n: self-review not refused (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" 'session=session_OTHER2 verdict=pass')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a different reviewer session passes" || no "$n: independent review refused (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-none" 'session=session_AUTHOR1')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: no trailer on the head commit: no session to compare, passes" || no "$n: missing trailer refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" -)"; rc=$?
  [ "$rc" = 2 ] && grep -q "no controller/review status" <<<"$out" && ok "$n: non-sensitive PR with no review artifact does NOT merge (an unposted BLOCK leaves none)" || no "$n: PR with no review artifact passed (rc=$rc): $out"
  rv() { run_label "$script" "$T/labels-none" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-ui" MERGE_GATE_AUTHOR_SESSION_CMD="cat $T/msg-author" MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-rv"; }
  st "$T/st-rv" 'failure|session=R1 BLOCK'; out="$(rv)"; rc=$?
  [ "$rc" = 1 ] && grep -q "not an approval (state=failure)" <<<"$out" && ok "$n: a posted BLOCK (failure status) refuses" || no "$n: a failure review status passed (rc=$rc): $out"
  st "$T/st-rv" 'pending|session=R1'; out="$(rv)"; rc=$?
  [ "$rc" = 2 ] && grep -q "still pending" <<<"$out" && ok "$n: a pending review waits" || no "$n: a pending review passed (rc=$rc): $out"
  # --- WHO posted it: only review.trusted counts
  st "$T/st-rv" 'success|session=R1|someone-else'; out="$(rv)"; rc=$?
  [ "$rc" = 2 ] && grep -q "no controller/review status" <<<"$out" && ok "$n: a success posted by another login does not approve" || no "$n: untrusted success passed (rc=$rc): $out"
  st "$T/st-rv" 'success|session=R1|ebda-builder[bot]'; out="$(rv)"; rc=$?
  [ "$rc" = 2 ] && ok "$n: a success posted by the builder bot does not approve" || no "$n: bot success passed (rc=$rc): $out"
  st "$T/st-rv" 'success|session=R1|voidengineer-911'; out="$(rv)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a success by the trusted login passes" || no "$n: trusted success refused (rc=$rc): $out"
  st "$T/st-rv" 'success|session=R2|someone-else' 'failure|session=R1'; out="$(rv)"; rc=$?
  [ "$rc" = 1 ] && grep -q "not an approval (state=failure)" <<<"$out" && ok "$n: an untrusted success newer than a trusted failure does not hide it" || no "$n: untrusted success hid a BLOCK (rc=$rc): $out"
  st "$T/st-rv" 'success|session=R1'; : > "$HOME/.claude/CLAUDE.md"; out="$(rv)"; rc=$?
  [ "$rc" = 1 ] && grep -q "no review.trusted value" <<<"$out" && ok "$n: no review.trusted value: nothing is approved (fails closed)" || no "$n: missing policy passed (rc=$rc): $out"
  echo 'review.trusted=voidengineer-911   # comment' > "$HOME/.claude/CLAUDE.md"
  echo '{"message":"Not Found"}' > "$T/st-rv"; out="$(rv)"; rc=$?
  [ "$rc" = 2 ] && grep -q "could not parse the review statuses" <<<"$out" && ok "$n: an error body instead of a status list fails closed" || no "$n: error body passed (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-ui" "$T/msg-author" 'verdict=pass reviewer=x')"; rc=$?
  [ "$rc" = 1 ] && grep -q "has no session=" <<<"$out" && ok "$n: a review status WITHOUT session= refuses (fails closed, was a vacuous pass)" || no "$n: sessionless review passed (rc=$rc): $out"
  # --- needs-ahmad: label + Approval-Entry comment from an allowlisted login
  out="$(sg "$script" "$T/labels-none" "$T/files-money" "$T/msg-none" 'session=R1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && grep -q "needs-ahmad label" <<<"$out" && grep -q "src/payments/refund.ts" <<<"$out" && ok "$n: money path without the label refused, and the refusal lists the triggering file" || no "$n: money path not refused/listed (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-auth" "$T/msg-none" 'session=R1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && ok "$n: auth path without needs-ahmad refused" || no "$n: auth path not refused (rc=$rc)"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-none" 'session=R1' "$T/cm-none")"; rc=$?
  [ "$rc" = 1 ] && grep -q "Approval-Entry" <<<"$out" && ok "$n: label alone is not enough: no Approval-Entry comment refused" || no "$n: label alone passed (rc=$rc): $out"
  for c in cm-wrong-login cm-no-format cm-empty-quote cm-bad-id cm-old-head cm-no-head cm-short-quote cm-unanchored cm-default cm-agent-id; do
    out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/$c")"; rc=$?
    [ "$rc" = 1 ] && ok "$n: approval comment rejected ($c)" || no "$n: bad approval accepted ($c, rc=$rc): $out"
  done
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: money path WITH needs-ahmad + allowlisted Approval-Entry + a review session passes" || no "$n: full approval did not pass (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/cm-wrong-login" /dev/null MERGE_GATE_APPROVAL_LOGINS=someone-else)"; rc=$?
  [ "$rc" = 0 ] && ok "$n: MERGE_GATE_APPROVAL_LOGINS configures the allowlist" || no "$n: allowlist env ignored (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-none" 'session=R1' "$T/cm-ok" /dev/null MERGE_GATE_APPROVAL_LOGINS=)"; rc=$?
  [ "$rc" = 1 ] && grep -q "no approval login is configured" <<<"$out" && ok "$n: an empty approval allowlist refuses (fails closed)" || no "$n: empty allowlist passed (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/cm-multiline")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: the Approval-Entry line inside a longer comment is accepted" || no "$n: multi-line approval refused (rc=$rc): $out"
  for c in cm-ruling cm-ruling2; do
    out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/$c")"; rc=$?
    [ "$rc" = 0 ] && ok "$n: a ruling id (STAMP-RULINGS-1 / RULING-...) is accepted as the Approval-Entry id ($c)" || no "$n: ruling id refused ($c, rc=$rc): $out"
  done
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=R1' "$T/cm-old-head")"; rc=$?
  [ "$rc" = 1 ] && grep -q "THIS head" <<<"$out" && ok "$n: an approval bound to an older head is refused (a push needs a fresh approval)" || no "$n: stale-head approval accepted (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-none" 'session=R1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && grep -q "no Claude-Session trailer" <<<"$out" && ok "$n: a sensitive PR whose head commit has no Claude-Session trailer fails closed" || no "$n: sensitive PR without a trailer passed (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-bypass" "$T/files-money" "$T/msg-none" 'session=R1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && ok "$n: fixes-main-red/hotfix do NOT waive needs-ahmad" || no "$n: bypass label waived needs-ahmad (rc=$rc)"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-author" 'session=session_AUTHOR1' "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && ok "$n: needs-ahmad does not waive the author==reviewer refusal" || no "$n: self-review passed with needs-ahmad (rc=$rc)"
  out="$(sg "$script" "$T/labels-na" "$T/files-money" "$T/msg-none" - "$T/cm-ok")"; rc=$?
  [ "$rc" = 2 ] && grep -q "no controller/review status" <<<"$out" && ok "$n: sensitive PR with NO review status waits, then gives up (exit 2)" || no "$n: sensitive PR without a review passed (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-na" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-money" MERGE_GATE_AUTHOR_SESSION_CMD="cat $T/msg-none" MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-ok" MERGE_GATE_COMMENTS_CMD="false")"; rc=$?
  [ "$rc" = 2 ] && grep -q "approval check fails closed" <<<"$out" && ok "$n: unreadable PR comments fail closed" || no "$n: unreadable comments did not fail closed (rc=$rc): $out"
  # --- narrowed sensitive paths
  out="$(sg "$script" "$T/labels-none" "$T/files-benign" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: design tokens / auth-ui-copy.md are not sensitive" || no "$n: benign paths flagged (rc=$rc): $out"
  out="$(sg "$script" "$T/labels-none" "$T/files-excluded" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: tests/, test/, docs/, fixtures/, *.md and *.test.* under money/auth names are not sensitive" || no "$n: excluded paths flagged (rc=$rc): $out"
  # --- identity service (apps/accounts): sessions, refresh tokens, identity code are sensitive; account UI copy and design tokens are not
  for apath in apps/accounts/src/data.ts apps/accounts/src/jwt.ts apps/accounts/src/keys.ts apps/accounts/src/passkeys.ts apps/accounts/src/otp.ts \
    apps/accounts/src/clients.ts apps/accounts/migrations/0005_login_attempt_nonce.sql apps/accounts/migrations/0009_refresh_sibling_issued.sql \
    apps/accounts/scripts/rotate-keys.mjs apps/accounts/wrangler.jsonc; do
    printf '%s\n' "$apath" > "$T/files-acct"
    out="$(sg "$script" "$T/labels-none" "$T/files-acct" "$T/msg-none" 'session=R1' "$T/cm-ok")"; rc=$?
    [ "$rc" = 1 ] && grep -q "needs-ahmad label" <<<"$out" && ok "$n: $apath needs the needs-ahmad label" || no "$n: $apath was not treated as sensitive (rc=$rc): $out"
  done
  for apath in apps/web/src/app/account-settings/page.tsx apps/web/src/components/AccountSettingsForm.tsx apps/accounts/README.md \
    apps/accounts/docs/session-design.md apps/accounts/src/jwt.test.ts apps/accounts/src/keys.spec.ts apps/accounts/tests/refresh.ts src/design/tokens.ts apps/web/src/lib/session-timer.ts; do
    printf '%s\n' "$apath" > "$T/files-acct"
    out="$(sg "$script" "$T/labels-none" "$T/files-acct" "$T/msg-none" '' "$T/cm-none")"; rc=$?
    [ "$rc" = 0 ] && ok "$n: $apath is not sensitive" || no "$n: $apath was flagged sensitive (rc=$rc): $out"
  done
  # --- migrations: additive is not sensitive; DROP / RENAME / TRUNCATE are; an unreadable diff is
  out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '' "$T/cm-none" "$T/diff-additive")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: an additive migration (ADD COLUMN / CREATE TABLE / CREATE INDEX) is not sensitive" || no "$n: additive migration flagged (rc=$rc): $out"
  for d in diff-DROP_TABLE_orders diff-ALTER_TABLE_orders_RENAME_TO_orders_old diff-TRUNCATE_orders; do
    out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '' "$T/cm-none" "$T/$d")"; rc=$?
    [ "$rc" = 1 ] && grep -q "migrations/0042_add_col.sql" <<<"$out" && ok "$n: destructive migration refused and listed ($d)" || no "$n: destructive migration passed ($d, rc=$rc): $out"
  done
  for d in diff-only-removed diff-deleted diff-renamed diff-delete-nowhere diff-update-nowhere; do
    out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '' "$T/cm-none" "$T/$d")"; rc=$?
    [ "$rc" = 1 ] && grep -q "migrations/0042_add_col.sql" <<<"$out" && ok "$n: migration shape is sensitive ($d)" || no "$n: migration shape passed ($d, rc=$rc): $out"
  done
  out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '' "$T/cm-none" "$T/diff-with-where")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: DELETE FROM / UPDATE with a WHERE is not destructive" || no "$n: scoped DELETE/UPDATE flagged (rc=$rc): $out"
  for fl in files-nested-docs files-nested-mocks; do
    out="$(sg "$script" "$T/labels-none" "$T/$fl" "$T/msg-none" '')"; rc=$?
    [ "$rc" = 1 ] && ok "$n: source dirs named docs/ or mocks/ inside money/auth code are NOT exempt ($fl)" || no "$n: nested exemption ($fl, rc=$rc): $out"
  done
  out="$(sg "$script" "$T/labels-none" "$T/files-pkg-tests" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: tests/ at a package root (apps/api/tests/payments) is exempt" || no "$n: package-root tests flagged (rc=$rc): $out"
  # --- static assets are not money/auth code (store#1228 deleted apps/marketing/public/logos/{paymob,kashier,instapay}.webp)
  for fl in files-logos files-static; do
    out="$(sg "$script" "$T/labels-none" "$T/$fl" "$T/msg-none" '')"; rc=$?
    [ "$rc" = 0 ] && ok "$n: static images/fonts under money names are not sensitive ($fl)" || no "$n: static asset flagged ($fl, rc=$rc): $out"
  done
  for fl in files-real-pay files-public-code; do
    out="$(sg "$script" "$T/labels-none" "$T/$fl" "$T/msg-none" '')"; rc=$?
    [ "$rc" = 1 ] && ok "$n: real payments code and public/*.ts|js stay sensitive ($fl)" || no "$n: payments code passed ($fl, rc=$rc): $out"
  done
  out="$(sg "$script" "$T/labels-none" "$T/files-public-static" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 0 ] && ok "$n: static extensions under public/ (txt, webmanifest, json, PDF, SVG, mp4, eot) are not sensitive" || no "$n: public static flagged (rc=$rc): $out"
  for k in cts vue py sql drizzle mig supa json-mig toml go; do
    out="$(sg "$script" "$T/labels-none" "$T/files-pub-$k" "$T/msg-none" '')"; rc=$?
    [ "$rc" = 1 ] && ok "$n: non-static or migration-dir file under a public path stays sensitive ($k)" || no "$n: public path passed ($k, rc=$rc): $out"
  done
  # negative check: with the static-asset exclusion removed, the logo fixture IS refused (the test can fail)
  sed -e 's/|\[[.]\](svg|png|webp|jpe?g|gif|ico|avif|woff2?|ttf|otf)\$//' -e '/public\//d' "$script" > "$(dirname "$script")/.gate-mut.$$.sh"; mut="$(dirname "$script")/.gate-mut.$$.sh"
  if ! cmp -s "$script" "$mut"; then
    out="$(sg "$mut" "$T/labels-none" "$T/files-logos" "$T/msg-none" '')"; rc=$?
    [ "$rc" = 1 ] && ok "$n: mutation (exclusion removed) refuses the logo fixture" || no "$n: mutation did not refuse logos (rc=$rc): $out"
  else no "$n: mutation sed did not change the gate"; fi
  rm -f "$mut"
  sed -e '/public\//d' "$script" > "$(dirname "$script")/.gate-mut2.$$.sh"; mut="$(dirname "$script")/.gate-mut2.$$.sh"
  out="$(sg "$mut" "$T/labels-none" "$T/files-pub-sql" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: mutation (public/ rule removed) still refuses db/public sql" || no "$n: public sql passed under mutation (rc=$rc)"
  out="$(sg "$mut" "$T/labels-none" "$T/files-public-static" "$T/msg-none" '')"; rc=$?
  [ "$rc" = 1 ] && ok "$n: mutation (public/ rule removed) refuses public static fixture, so that test can fail" || no "$n: public rule removal not detected (rc=$rc)"
  rm -f "$mut"
  out="$(sg "$script" "$T/labels-none" "$T/files-mig" "$T/msg-none" '' "$T/cm-none" /dev/null)"; rc=$?
  [ "$rc" = 1 ] && ok "$n: a migration whose diff cannot be read is sensitive (fails closed)" || no "$n: unreadable migration diff passed (rc=$rc): $out"
  # --- fail closed: a failing gh must never read as "no session" = pass
  out="$(run_label "$script" "$T/labels-none" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-ui" MERGE_GATE_AUTHOR_SESSION_CMD="false" MERGE_GATE_REVIEW_SESSION_CMD="cat $T/st-ok")"; rc=$?
  [ "$rc" = 2 ] && grep -q "author session check fails closed" <<<"$out" && ok "$n: failing gh on the head commit read fails closed (exit 2)" || no "$n: failing author lookup did not fail closed (rc=$rc): $out"
  out="$(run_label "$script" "$T/labels-none" "" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="cat $T/files-ui" MERGE_GATE_AUTHOR_SESSION_CMD="cat $T/msg-author" MERGE_GATE_REVIEW_SESSION_CMD="false")"; rc=$?
  [ "$rc" = 2 ] && grep -q "reviewer separation check fails closed" <<<"$out" && ok "$n: failing gh on the review artifact read fails closed (exit 2)" || no "$n: failing reviewer lookup did not fail closed (rc=$rc): $out"
done

# An approved native result may replace the legacy session evidence only if the
# verifier from the immutable base still passes and Ahmad's approval is present.
review_repo="$T/store"
mkdir -p "$review_repo/.github/workflows" "$review_repo/scripts/ci" "$review_repo/scripts/foundation" "$T/review-bin"
git -C "$review_repo" init -q
printf '{}\n' > "$review_repo/.github/protected-review-provenance.json"
touch "$review_repo/scripts/ci/review-policy-github.mjs" "$review_repo/scripts/ci/review-provenance.mjs"
touch "$review_repo/scripts/foundation/protected-provenance-policy.mjs"
cat > "$review_repo/scripts/ci/protected-review.mjs" <<'JS'
const [, , repo, number, head] = process.argv;
const ok = repo === 'Ebda-AI-Studio/ebda-store' && number === '7' &&
  head === 'aaaaaaa1bbbbbbb2ccccccc3ddddddd4eeeeeee5' && process.env.TEST_PROTECTED_REVIEW === 'approved';
console.log(JSON.stringify({ ok, baseCommit: process.env.TEST_REVIEW_BASE }));
JS
git -C "$review_repo" add .github scripts
git -C "$review_repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm 'test: use trusted base fixture'
review_base="$(git -C "$review_repo" rev-parse HEAD)"
echo 'throw new Error("Working tree must not be read");' > "$review_repo/scripts/ci/protected-review.mjs"
review_head=aaaaaaa1bbbbbbb2ccccccc3ddddddd4eeeeeee5
jq --arg head "$review_head" '.headRefOid=$head' "$T/view.json" > "$T/protected-view.json"
cat > "$T/review-bin/gh" <<'SH'
#!/usr/bin/env bash
case "$2" in
  repos/Ebda-AI-Studio/ebda-store) echo main ;;
  repos/Ebda-AI-Studio/ebda-store/branches/main) echo "$TEST_REVIEW_BASE" ;;
  repos/Ebda-AI-Studio/ebda-store/commits/*/status) echo "Verified protected review: exact-native-evidence-observed" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$T/review-bin/gh"
run_protected() (
  cd "$ROOT" || exit 2
  export PATH="$T/review-bin:$PATH"
  export TEST_PROTECTED_REVIEW="$2" TEST_REVIEW_BASE="$review_base"
  export MERGE_GATE_VIEW_CMD="cat $T/protected-view.json" MERGE_GATE_REQUIRED_JSON='["Gate"]'
  export MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_LABELS_CMD="cat $T/labels-na"
  export MERGE_GATE_FILES_CMD="cat $T/files-money" MERGE_GATE_COMMENTS_CMD="cat $3"
  export MERGE_GATE_AUTHOR_SESSION_CMD="false" MERGE_GATE_REVIEW_SESSION_CMD="false"
  bash "$1" 7 "$review_head" --repo Ebda-AI-Studio/ebda-store --workflows "$review_repo/.github/workflows"     --protected-review --polls 1 --interval 0 --dry-run 2>&1
)
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(run_protected "$script" approved "$T/cm-ok")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: fresh base-verified native review passes with exact owner approval" || no "$n: fresh native review rejected: $out"
  out="$(run_protected "$script" revoked "$T/cm-ok")"; rc=$?
  [ "$rc" = 1 ] && grep -q 'protected review is no longer valid' <<<"$out" && ok "$n: revoked native review refuses enqueue" || no "$n: revoked review accepted: $out"
  out="$(run_protected "$script" approved "$T/cm-none")"; rc=$?
  [ "$rc" = 1 ] && grep -q 'THIS head' <<<"$out" && ok "$n: native review preserves the exact owner approval check" || no "$n: missing owner approval accepted: $out"
done

# ---- the REAL status read (no seam): every page is read. A fake gh serves page 2 only when --paginate is passed, as gh does.
mkdir -p "$T/page-bin"
st "$T/page1" 'success|session=R2|ebda-builder[bot]'
cat > "$T/page-bin/gh" <<'SH'
#!/usr/bin/env bash
case "$*" in
  *statuses*) cat "$PAGE1"; case " $* " in *" --paginate "*) cat "$PAGE2" ;; esac ;;
  *headRefOid*) cat "$VIEW" ;;
esac
SH
chmod +x "$T/page-bin/gh"
paged() { # paged <script>
  env -u MERGE_GATE_VIEW_CMD PATH="$T/page-bin:$PATH" PAGE1="$T/page1" PAGE2="$T/page2" VIEW="$T/view.json" MERGE_GATE_REQUIRED_JSON='["Gate"]' \
    MERGE_GATE_LABELS_CMD="true" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_FILES_CMD="echo src/ui/Button.tsx" MERGE_GATE_AUTHOR_SESSION_CMD="true" \
    MERGE_GATE_MAX_TICKS=2 bash "$1" 7 "$SHA" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 --dry-run 2>&1
}
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  st "$T/page2" 'success|session=R1'; out="$(paged "$script")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a trusted approval on page 2 of the statuses is found" || no "$n: page 2 approval missed (rc=$rc): $out"
  st "$T/page2" 'failure|session=R1'; out="$(paged "$script")"; rc=$?
  [ "$rc" = 1 ] && grep -q "not an approval (state=failure)" <<<"$out" && ok "$n: a trusted failure on page 2 beats a newer bot success on page 1" || no "$n: page 2 failure lost (rc=$rc): $out"
done

# ---- the REAL file list and head commit (no seam). Like gh: `pr view --json files` stops at 100 files and `--json commits` at
# 100 commits; the REST files list serves page 2 only with --paginate. The fake applies the caller's own --jq.
mkdir -p "$T/big-bin"
cat > "$T/big-bin/gh" <<'SH'
#!/usr/bin/env bash
q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done
echo "$*" >> "$GHLOG"
case "$*" in
  *statuses*) cat "$STATUSES" ;;
  *"/files"*) jq -r "$q" "$FILES1"; case " $* " in *" --paginate "*) jq -r "$q" "$FILES2" ;; esac ;;
  *"/commits/"*) jq -r "$q" "$HEADC" ;;
  *"--json files"*) jq -r '.[].filename' "$FILES1" ;;
  *"--json commits"*) echo "commit number 100, not the head" ;;
  *headRefOid*) cat "$VIEW" ;;
esac
SH
chmod +x "$T/big-bin/gh"
jq -n '[range(100) | {filename: "src/ui/f\(.).tsx"}]' > "$T/f100.json"
jq -n '[{filename: "apps/store/src/payments/charge.ts"}]' > "$T/f-money.json"
jq -n '[{filename: "src/ui/old-charge.ts", previous_filename: "src/payments/charge.ts"}]' > "$T/f-moved.json"
jq -n '[range(2900) | {filename: "src/ui/g\(.).tsx"}]' > "$T/f2900.json"
echo '[]' > "$T/f0.json"
echo '{"commit":{"message":"x\n\nClaude-Session: https://claude.ai/code/AUTHOR"}}' > "$T/headc.json"
st "$T/st-big" 'success|session=REVIEWER'
big() { # big <script> <changedFiles> <files-page-1> <files-page-2> [head-commit-json]
  jq --argjson c "$2" '. + {changedFiles: $c, isDraft: false}' "$T/view.json" > "$T/view-big.json"
  env -u MERGE_GATE_VIEW_CMD -u MERGE_GATE_FILES_CMD -u MERGE_GATE_AUTHOR_SESSION_CMD PATH="$T/big-bin:$PATH" GHLOG="$T/gh-big.log" \
    VIEW="$T/view-big.json" FILES1="$3" FILES2="$4" HEADC="${5:-$T/headc.json}" STATUSES="$T/st-big" \
    MERGE_GATE_REQUIRED_JSON='["Gate"]' MERGE_GATE_LABELS_CMD="true" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_MAX_TICKS=2 \
    bash "$1" 7 "$SHA" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 --dry-run 2>&1
}
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  out="$(big "$script" 101 "$T/f100.json" "$T/f-money.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "lacks the needs-ahmad label" <<<"$out" && ok "$n: a payment file at place 101 is caught" || no "$n: file 101 missed (rc=$rc): $out"
  out="$(big "$script" 101 "$T/f100.json" "$T/f-moved.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "src/payments/charge.ts" <<<"$out" && ok "$n: the old name of a renamed payment file counts" || no "$n: previous name missed (rc=$rc): $out"
  out="$(big "$script" 162 "$T/f100.json" "$T/f0.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "may be short (100 read, changedFiles=162" <<<"$out" && ok "$n: a short file list is refused" || no "$n: short list passed (rc=$rc): $out"
  out="$(big "$script" 3000 "$T/f100.json" "$T/f2900.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "may be short (3000 read" <<<"$out" && ok "$n: a list at GitHub's 3000 limit is refused" || no "$n: 3000 limit passed (rc=$rc): $out"
  out="$(big "$script" 100 "$T/f100.json" "$T/f0.json")"; rc=$?
  [ "$rc" = 0 ] && ok "$n: a complete list of ordinary files passes" || no "$n: complete list refused (rc=$rc): $out"
  echo '{"commit":{"message":"x\n\nClaude-Session: https://claude.ai/code/REVIEWER"}}' > "$T/headc-self.json"
  out="$(big "$script" 100 "$T/f100.json" "$T/f0.json" "$T/headc-self.json")"; rc=$?
  [ "$rc" = 1 ] && grep -q "is the author session" <<<"$out" && ok "$n: the author session is read from the exact head commit" || no "$n: head commit not read (rc=$rc): $out"
done

# ---- a draft is refused before anything: a skipped required check must not make the gate close and reopen it
jq '.isDraft = true | .statusCheckRollup[0].conclusion = "SKIPPED"' "$T/view.json" > "$T/view-draft.json"
for script in "$ROOT/ops/merge-gate.sh" "$ROOT/os/ops/merge-gate.sh"; do
  n="${script#"$ROOT"/}"
  : > "$T/gh-big.log"
  out="$(env PATH="$T/big-bin:$PATH" GHLOG="$T/gh-big.log" MERGE_GATE_VIEW_CMD="cat $T/view-draft.json" MERGE_GATE_REQUIRED_JSON='["Gate"]' \
    MERGE_GATE_LABELS_CMD="true" MERGE_GATE_MAIN_WORKFLOW=none MERGE_GATE_NOCI_MIN=0 MERGE_GATE_MAX_TICKS=2 MERGE_GATE_MERGE_CMD="true" MERGE_GATE_MQ_SLEEP=0 \
    bash "$script" 7 "$SHA" --repo Acme/widget --workflows "$T" --polls 1 --interval 0 2>&1)"; rc=$?
  [ "$rc" = 1 ] && grep -q "PR is a draft" <<<"$out" && ! grep -qE "^pr (close|reopen)" "$T/gh-big.log" && ok "$n: a draft is refused and never closed and reopened" || no "$n: draft handled wrong (rc=$rc, gh: $(cat "$T/gh-big.log")): $out"
done
echo "merge-gate-canon: $p passed, $f failed"
[ "$f" -eq 0 ]
