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
| errexit / early exit | any `set` option cluster containing `+e` (`set +e`, `+eu`, `+ex`, `-u +e`, `+o errexit`), a line that is only `exit 0`, `cmd \|\| exit 0`, or an `exit 0 &&` / `exit 0;` prefix, newly present in a verify, smoke, rollback, health or deploy step (line based) |
| skip flag | an `env:` entry `SKIP*`, `DISABLE*`, `BYPASS*`, `NO_VERIFY*` or `DRY_RUN*` set to `1`/`true`/`yes`/`on`/`${{ true }}` (a trailing `# comment` does not hide it) at step, job or workflow level, or an inline `SKIP_X=1 cmd` prefix, newly present anywhere in the workflow |
| deploy command replaced | a job that held the deploy command (`wrangler deploy` / `versions deploy` / `publish`, `pages deploy`) no longer EXECUTES it: text inside `echo`/`printf` arguments, a trailing comment or a step `name:` does not count as the command |
| trigger filters | `branches:` loses an entry (`[main]` -> `[never]`) or gains a negation of one (`[main, '!main']`); `branches-ignore:` newly excludes a branch the trigger ran on; `paths-ignore:` gains a catch-all (`**`, `*`, `**/*`); a `paths:` filter is added to a trigger that had none, or loses an entry |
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
- It does not judge what a verify step checks. A gutted command is recognised by the listed shapes (`|| true`, echo-only, `exit 1` -> `exit 0`, "skipped"); other ways to neutralise a script body (editing the called script, `set +e` hidden inside a called script, redirecting output) are not seen; `set +e` written in the workflow step itself IS detected. Editing `ops/deploy-verify.mjs` itself is outside this guard.
- **Not detected (evasions that remain, listed so nobody reads the guard as stronger than it is):**
  - skip flags under other names (`NO_SMOKE=1`, `CI_FAST=1`, `QUICK=1`), flags set outside the workflow file (repo/environment variables), and flags written through `echo "SKIP_X=1" >> "$GITHUB_ENV"`;
  - `shell: bash {0}` (turns off the default `bash -e`), `shell: sh`, or any other `shell:` change;
  - swallowing a failure in ways other than the listed ones: `cmd || echo failed`, `cmd; true`, `trap 'exit 0' ERR`, a bare `exit`, `return 0`, `set +e` hidden in a called script, output redirected to `/dev/null` with `|| :` spelled differently;
  - the deploy command hidden behind a variable or an alias (`$CMD`, `npx wr""angler deploy`), a `wrangler` config change that points the deploy at nothing, or `--dry-run` spelled as an env var;
  - editing the script a control step calls (`ops/deploy-verify.mjs`, `scripts/smoke.mjs`): the step is unchanged, its behaviour is not;
  - filters in flow style (`on: { push: { branches: [main] } }`), `branches-ignore`/`paths` expressed through `if: github.ref == ...` (an `if:` diff on a control IS flagged, one on the deploy step itself is not), a `paths-ignore` that narrows without a catch-all (`paths-ignore: ['src/**']` is not flagged), and workflow-level `if:`-like conditions in a reusable workflow's caller.
- Any `if:` diff on a control is flagged, including harmless rewordings (cost: a label on those PRs).
- Tests: `test/deploy-weaken-guard.test.ts`: a variant per control that deletes or disables it, per bypass the reviewer found (comments, gutted commands, conditional skips, moved controls, trigger/dry-run/timeout/runs-on/concurrency, CRLF), benign edits (none flagged), the label decision, and the CLI on a real git repo.
