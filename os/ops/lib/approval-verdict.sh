# shellcheck shell=bash
# approval-verdict.sh: the ONE reader of "is this PR approved, and for which commit?" for every script that acts on an approval.
#
#   gh pr view <pr> -R <repo> --json comments,reviews | approval_verdict <trusted-logins, comma separated>
#     prints "APPROVE <sha>"  and returns 0, or
#     prints "NO <reason>"    and returns 1. Unreadable input is a NO.
#
# The rule is about structure, not wording, so there is no list of "bad words" to escape:
#   1. Only trusted accounts are heard (the repos are public: anyone can comment). An empty list hears nobody.
#   2. An approval is a comment that holds NOTHING but the approval line and, optionally, the fixed evidence block:
#         APPROVE head=<sha>            (also "APPROVE <sha>", "APPROVE @<sha>", "APPROVE (carried) head=<sha>"; 9 to 40 characters)
#
#         Evidence:
#         - review: <file>.md s<number>
#         - ci: <passed>/<total>
#         - session: <id>
#      Remarks go in a separate comment BEFORE the approval.
#   3. The newest approval counts, and ANY other trusted comment or review written at the same second or later stops it.
#      A formal GitHub approval with no text does not object (and is not the reviewer's verdict either).
#      "Later" counts from the reviewer's OWN newest approval: a carried one is a machine's comment and answers no objection, so an
#      objection written in the moment before a carry is posted still stops the next reader.
#   4. A trusted "Request changes" review stops it whenever it was written, until it is dismissed on GitHub.
#   5. Any edited trusted comment or review stops it: gh does not say when it was edited or what it said. The marker is
#      includesCreatedEdit (gh has no lastEditedAt); a missing marker counts as edited. A hidden approval is no approval.
#   6. A trusted BLOCK comment naming the approved commit stops it, also when it is older.
# When in doubt it refuses: the cost is one more review.
# Test: os/ops/tests/stamp-carry.test.sh
approval_verdict() {
  local out
  out="$(jq -r --arg t "${1:-}" '
    def clean: "\\AAPPROVE( \\(carried\\))? (head=|@)?(?<s>[0-9a-f]{9,40})(\\n\\nEvidence:(\\n- (review: [A-Za-z0-9._-]+\\.md s[0-9]+|ci: [0-9]+/[0-9]+|session: [0-9a-f-]{8,36}|carried-from: [0-9a-f]{40}|files: [0-9]+))+)?\\z";
    def text: (.body // "") | gsub("\r\n"; "\n") | sub("[ \\t\\n]+\\z"; "");
    def heard($ok): map(select((.author.login // "") as $a | $ok | index($a) != null));
    ($t | split(",") | map(select(. != ""))) as $ok
    | if ((.comments | type) != "array") or ((.reviews | type) != "array") then "NO comments or reviews are missing from the answer" else
        (.comments | heard($ok) | map({at: .createdAt, edited: (.includesCreatedEdit != false), text: text}
          + {sha: (if .isMinimized == false and (text | test(clean)) then (text | capture(clean).s) else null end), quiet: false})) as $c
        | (.reviews | heard($ok) | map({at: .submittedAt, edited: (.includesCreatedEdit != false), text: text, sha: null,
            quiet: (.state == "APPROVED" and text == ""), changes: (.state == "CHANGES_REQUESTED")})) as $r
        | ($c + $r) as $all
        | ($c | map(select(.sha != null)) | max_by(.at)) as $ap
        | ($c | map(select(.sha != null and (.text | startswith("APPROVE (carried)") | not))) | max_by(.at)) as $own
        | if $own == null then "NO no clean APPROVE comment by a trusted author"
          elif any($all[]; .edited) then "NO a trusted comment or review was edited (delete it, then approve again)"
          elif any($all[]; (.at | type) != "string") then "NO a trusted comment or review has no time"
          elif any($r[]; .changes) then "NO a trusted review requests changes (dismiss it on GitHub once it is answered)"
          elif any($all[]; .sha == null and (.quiet | not) and .at >= $own.at) then "NO a trusted comment or review follows the approval"
          elif any($c[]; .sha == null and (.text | contains("BLOCK") and contains($ap.sha[0:9]))) then "NO a trusted BLOCK names the approved commit"
          else "APPROVE " + $ap.sha end
      end' 2>/dev/null)" || out=""
  case "$out" in
    "APPROVE "*) printf '%s\n' "$out"; return 0 ;;
    "NO "*) printf '%s\n' "$out"; return 1 ;;
    *) echo "NO could not read the PR's comments and reviews"; return 1 ;;
  esac
}
