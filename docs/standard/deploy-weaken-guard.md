# Weakening a deploy workflow needs the deploy-change label

Canon D07-008 / D07-011. The `deploy-change` label exists for changes Ahmad must see before they auto-deploy: money, auth, destructive migrations, infrastructure deletes. A diff that REMOVES or SWITCHES OFF the safety around a deploy is the same class, and before this guard it needed nothing: adding a deploy step was reviewed, deleting the verify step was not caught.

## The rule
A PR that changes a deploy workflow (paths in `ci/deploy-change/weaken-paths.json`, the ONE list) fails unless it carries the `deploy-change` label when, against the base, it:

| control | weakened when |
|---|---|
| verify | fewer steps/jobs that verify the live deploy (`deploy-verify`, `headers-live`, "verify") |
| rollback | fewer rollback steps/jobs, or the job is switched off |
| health-commit | fewer steps that wait on `/health` or the deployed commit |
| smoke | fewer smoke steps/jobs |
| needs | a job's `needs:` lost an entry, or a job others depend on was removed |
| workflow | the deploy workflow file is deleted |

"Switched off" = the step or its job gained `if: false` (also `0`, `${{ false }}`) or `continue-on-error: true`. Adding controls, rewording a step that stays a verify step, adding a `needs` entry, new env vars, timeouts and comments are not flagged.

## Wire it in a product repo
Copy `ci/deploy-change/weaken-guard.mjs` and `weaken-paths.json` next to the repo's `deploy-change-label.mjs` and call it from the same job:

```
node scripts/ci/weaken-guard.mjs --base "$BASE_SHA" --labels '${{ toJSON(github.event.pull_request.labels.*.name) }}' --config scripts/ci/weaken-paths.json
```

Exit 0 ok, 1 weakened without the label (the message names the file and the control), 2 unreadable input (fail closed: the job fails). Trim `workflowPaths` to the repo's deploy workflow names.

## Limits (measured by the tests, not hidden)
- Text-subset YAML parser (jobs at indent 2, steps at indent 6, no anchors): a workflow written another way is not understood. The guard counts controls by name/uses/run text; a control renamed to a name that matches no pattern reads as removed (flagged, safe direction), a non-control step renamed to match one reads as added (not flagged).
- It does not judge what a verify step checks, only that it exists and is on.
- Tests: `test/deploy-weaken-guard.test.ts`, one fixture variant per control that deletes or disables it (all flagged), a set of benign edits (none flagged), and the CLI on a real git repo.
