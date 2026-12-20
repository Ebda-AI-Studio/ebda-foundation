# D05-002: additional evidence for Codex-assisted changes

**Status:** proposed, not active. This PR adds a read-only preflight and tests. It changes no merge workflow, required check, repo setting, or protected-path classification.

## What is different

Treat the approved signing account as the accountable author for a Codex-assisted change. GitHub must verify the exact head's signature and identify the same allowlisted GitHub user as the commit author and signer. The signed commit must declare `Assisted-by: Codex`. This is a signed statement by the accountable author, not a claim that GitHub can attest to a local Codex session.

Require a separate code-review receipt that is published by the installed Codex GitHub App, pinned by its immutable GitHub user ID. The App must report a completed review for the full current head SHA, with no findings. Reject missing, stale, malformed, duplicate, or non-clear evidence. Treat app review as independent review evidence, never as Ahmad's approval.

## What is unchanged

- The existing Claude workflow remains available and unchanged.
- The repository's required CI, head protection, merge queue, and final owner approval all remain mandatory.
- Billing, auth, and destructive changes still require the existing exact-head human approval and applicable deploy review. No approval carries to a new commit.
- Never trust pins, status, or review payloads supplied by a PR branch. Read GitHub metadata with trusted code and confirm the authenticated App is the repository's installed reviewer before enabling the alternate path.
- Do not silently bypass a failed AI check. Any future adapter must publish only a real, independently verified review and still pass the repository's required checks.

## Staged policy format

The fixed trusted default-branch file `.github/protected-review-provenance.json` is absent by default. It can name native reviewers by immutable user IDs without any provider, or optionally specify a positive safe-integer `codexReviewerBotId`. An empty native list is valid only with an explicit bot pin. Parsing a pin does not verify an App installation, create an approval, or activate Codex review. Review the actual installation permissions, identity pin, and exact-head positive and negative evidence separately before enabling the optional App path.

## Rollout

1. Review and test this preflight in Foundation. It only returns an evidence verdict, not a merge decision.
2. Verify a positive and negative case on new signed heads; confirm the bot metadata with the repository installation and record rollout approval. The current Store #1567 head is unsigned; the reviewer receipt alone is insufficient.
3. In a separate Store integration, pin trust settings in the reviewed default branch, wire a read-only GitHub evidence retrieval step into the protected flow, and test that the old path, ordinary CI, human approval and queue keep working. Do not roll this out to other repos implicitly.

Source: [GitHub GraphQL GitSignature](https://docs.github.com/en/graphql/reference/git#git-signature), [existing Ebda merge gate](../ops/merge-gate.sh).
