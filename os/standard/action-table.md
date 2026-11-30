# Action table (canon D02-015, constitution rule 9)

Act alone on reversible or informational work. WAIT for Ahmad on money out, refunds, disputes, legal promises and irreversible sends.

- Table: `os/config/action-table.json`. Classes: `money-out`, `refund`, `dispute`, `legal-promise`, `irreversible-send`, each with the decision, the default taken and the cost if wrong.
- Hook: `os/ops/hooks/action-table.sh` (PreToolUse for Bash and MCP tools). A `queued` match is denied (exit 2) and appended to the approvals-queue file (`ACTION_TABLE_QUEUE`, default `~/.claude/handoff/approvals-queue.md`) as decision / default taken / cost if wrong / the action (secrets masked), so the session continues with the rest of its plan.
- `auto` rules are explicit carve-outs checked first: `gh pr merge` (gated by `ops/merge-gate.sh`), the merge gate scripts, notifying Ahmad, tests/linters, read-only MCP verbs. Anything unmatched is allowed.
- Matching is per shell segment after tokenising (also inside `bash -c`), so a commit message or an `echo` that mentions `stripe refunds create` does not match.
- Approval = the entry marked `- status: approved` plus a `- quote:` line with Ahmad's words as relayed by the main session (constitution rule 11). That exact action then passes.
- Limits: legal-promise detection is by channel (e-sign, outbound mail), not by message content; wording inside a WhatsApp or email body is not inspected. A missing config allows the call but prints `gate NOT active` on stderr.
- NOT installed: the hook carries no `claude-hook:` marker and is not in `os/ops/install-hooks.sh`. Installing it is one table line there, done when Ahmad says so.
- Test: `os/ops/tests/action-table.test.sh`.
