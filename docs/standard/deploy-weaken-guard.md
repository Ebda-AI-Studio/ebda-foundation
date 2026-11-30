# Weakening a deploy workflow needs the deploy-change label

Canon D07-008 / D07-011. The `deploy-change` label exists for changes Ahmad must see before they auto-deploy: money, auth, destructive migrations, infrastructure deletes. A diff that REMOVES or SWITCHES OFF the safety around a deploy is the same class, and before this guard it needed nothing: adding a deploy step was reviewed, deleting the verify step was not caught.

## The rule
A PR that changes a deploy workflow (paths in `ci/deploy-change/weaken-paths.json`, the ONE list) fails unless it carries the `deploy-change` label when, against the base, it:

| weakening | flagged when |
|---|---|
| control removed | a verify (`deploy-verify`, `headers-live`, "verify"), rollback, health-commit (`/health`, wait for deploy/commit) or smoke unit has fewer copies IN ITS JOB: counted per job, so a control moved or renamed to another job counts as removed |
| control switched off or conditioned | ANY changed or added `if:` or `continue-on-error:` on a control step or job (`if: false`, `${{ false }}`, `if: github.event_name == ...`, rollback `if: cancelled()`, a reworded `if:`); identical to base passes |
| command gutted | `|| true` / `|| :` appended in a control step, a control step reduced to `run: true`, `:` or `echo ...`, text saying skipped, `exit 1` turned into `exit 0` |
| control moved | a control appears in a job that does not (transitively) `needs:` the job holding the deploy command |
| needs | a job's `needs:` lost an entry, or a job others depend on was removed |
| deploy itself | `on:` lost a trigger (push, ...); `--dry-run` added; a job's `timeout-minutes` lowered or deleted; `runs-on` changed; the top-level `concurrency:` deleted |
| workflow | the deploy workflow file is deleted |

Whole-line `#` comments are removed before parsing (a commented-out control is not live) and CRLF is normalised. Adding controls, rewording a step that stays a control, adding a `needs`/trigger entry, a longer timeout, new env vars and comments are not flagged.

## Wire it in a product repo
Copy `ci/deploy-change/weaken-guard.mjs` and `weaken-paths.json` next to the repo's `deploy-change-label.mjs` and call it from the same job:

```
node scripts/ci/weaken-guard.mjs --base "$BASE_SHA" --labels '${{ toJSON(github.event.pull_request.labels.*.name) }}' --config scripts/ci/weaken-paths.json
```

Exit 0 ok, 1 weakened without the label (the message names the file and the control), 2 unreadable input (fail closed: the job fails). Trim `workflowPaths` to the repo's deploy workflow names.

## Limits (measured by the tests, not hidden)
- Text-subset YAML parser (jobs at indent 2, job keys at 4, steps `- ` at 6, no anchors, no `<<:` merges, no reusable-workflow `uses:` jobs whose controls live in the callee): a workflow written another way is not understood. Controls are recognised by name/uses/run text; a control renamed to match no pattern reads as removed (flagged, the safe direction), a non-control step renamed to match one reads as added (not flagged).
- It does not judge what a verify step checks. A gutted command is recognised by the listed shapes (`|| true`, echo-only, `exit 1` -> `exit 0`, "skipped"); other ways to neutralise a script body (editing the called script, `set +e`, redirecting output) are not seen. Editing `ops/deploy-verify.mjs` itself is outside this guard.
- Any `if:` diff on a control is flagged, including harmless rewordings (cost: a label on those PRs).
- Tests: `test/deploy-weaken-guard.test.ts`: a variant per control that deletes or disables it, per bypass the reviewer found (comments, gutted commands, conditional skips, moved controls, trigger/dry-run/timeout/runs-on/concurrency, CRLF), benign edits (none flagged), the label decision, and the CLI on a real git repo.
