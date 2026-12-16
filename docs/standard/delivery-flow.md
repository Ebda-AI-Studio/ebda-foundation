# Standard: the delivery flow stays optimized (FLOW-OPT-1)

**Rule (Ahmad 2026-12-16, Ruling FLOW-OPT-1).** Every Ebda session (controller, builders, verifiers, in this repo and every product) works this way, and keeps measuring so it stays this way. A finding that the flow got slower is a finding like any bug: measure, name the leak, change the flow, record it here.

## 1. Measure where time is lost before changing anything

Measure from real sources, never from memory:

- rework rounds per PR (review BLOCKs and red CI runs per head, and what kind each was),
- PR CI red rate on `pull_request` runs and on `merge_group` runs (separately; a burst on the queue is not a queue problem),
- PR lead time, open to merge (median and p90),
- open rows by status from the register count script (never typed).

Baseline measured 2026-12-16 on ebda-store: 5 of 6 review BLOCKs were catchable by a local run (unit test, guard test, PR body section, startup budget); each costs about 16 minutes of CI, a fresh review and a hand-off, and a PR often went 2 or 3 rounds; lead time median 4 h, p90 19 h; 12 of the last 40 PR CI runs red; the merge-queue failures were one burst (00:55-04:01 UTC, Security Audit) and clean after.

## 2. Preflight before every push (builders)

Before every push a builder runs, from the changed-file list:

1. the related tests for EVERY test config that covers the changed files (unit, workers-test, workers-do: the production runtime, M11); "no test files found" is not a pass and is written as such,
2. the guard tests for the area (host/zone, capability coverage, i18n, repo guards),
3. the PR body section check (including `## Mutation check`),
4. for API changes, the worker startup budget against `origin/main`.

The PR body carries a `## Preflight` section: the commands and their pass counts. It stays OUT of the pre-push hook (MAC-LIGHT-1 keeps that hook light); it is a script the builder runs.

## 3. Review in parallel with CI (controller)

The independent review starts when the head is pushed, at the same time as CI, not after CI. The stamp is given only when the review approved THAT head and the required checks are green at the same head; a head that moved during review means a new chain. This saves about 16 to 30 minutes per PR. It pays only when preflight is in place (no Opus review spent on heads that turn red anyway).

## 4. One chain per PR

A merge chain refuses to start when one is already running on that PR. Chains run per PR in parallel, never one after another in one runner (a red PR must not hold a green one behind it).

## 5. Land before launching more

Respect the open-PR cap (M05, amended by CAP-P1-1216: 20 NON-DRAFT open PRs). When open PRs near the cap, merge first, then open. Urgent work never waits on the cap: a P1 finding, money, security or red-main fix starts with `WT_PRIORITY=p1` (allowed and logged); waiting on a WIP limit for a P1 is the waste the cap exists to prevent. Build in groups (one PR per group of rows), and split a group when one part needs a stricter review (money, auth) so the rest is not held by it.

## 6. Verification is split by tool, and kept ahead of merges

One browser verifier (the browser is shared: one user at a time) and one evidence verifier (no browser: the live commit contains the merge, a named test fails if the behaviour breaks, public HTTP proved with curl). Merged rows must not pile up waiting for a check.

## 7. Change method after repeated rounds

Two review rounds on the same PR for the same kind of problem means stop patching: write a one-page design with a table of every case and the expected result, have it reviewed, then code it with one test that walks the whole table.

## 8. Ask the owner at once

Anything only Ahmad can decide is asked the moment it appears (ASK-AHMAD-AT-ONCE-1216), with a recommended option first; it is never parked in a list while he is present.

## 9. The ETA is computed, with measured and assumed parts named

An ETA states which numbers are measured (counts from the script, merge and close rates) and which are assumed (PRs per group, rounds per PR), and is re-measured at least daily.

## Enforcers (constitution rule 2)

| Part | Enforcer | State |
|---|---|---|
| 2. Preflight | `scripts/ci/preflight.sh` in each product + PR body check requiring `## Preflight` (warn-only first) | being added in ebda-store (2026-12-16) |
| 3, 4. Parallel review, one chain per PR | the controller's chain script (review in parallel, same-head stamp, refuses a second chain) | controller script; move into `os/ops/` next |
| 5. Open-PR cap + p1 pass | `os/ops/new-task-worktree.sh` cap check (M05, CAP-P1-1216), `os/ops/tests/new-task-worktree.test.sh` | enforced |
| 1, 6, 7, 8, 9 | | stated-only (controller procedure, `loop/LOOP.md`) |
