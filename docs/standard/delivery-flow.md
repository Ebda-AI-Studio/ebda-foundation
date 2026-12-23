# Standard: the delivery flow stays optimized (FLOW-OPT-1)

**Rule (Ahmad 2026-12-16, Ruling FLOW-OPT-1, amended the same day by CAP-P1-1216 and HEAVY-ON-CI-1216).** Every session (controller, builders, verifiers, in this repo and every product) works this way, and keeps measuring so it stays this way. A finding that the flow got slower is a finding like any bug: measure, name the leak, change the flow, record it here.

**Portable.** Parts 1-15 are written for any AI agent team shipping through PRs, CI and a merge queue (they are meant to travel into Ahmad's Claude kit). Ebda specifics (rule ids, script paths, numbers) are in parentheses or in the "Ebda wiring" table at the end.

## Team shape

- **Controller** (one, the main session): owns the queue, relays findings, drives every merge, records decisions; never the author of what it reviews.
- **Builders** (as many as there are independent pieces of work, no fixed cap: NO-CAPS-1222): each owns a lane or theme, one grouped PR per theme, never two builders on the same files.
- **Verifiers** (as many as there are rows to prove), split by tool: the signed-in **browser** is shared, so one agent uses it at a time; **evidence** verifiers work without it (live commit contains the merge, a named test fails if the behaviour breaks, public HTTP proved with curl).
- **Independent reviewer** (fresh agent per review, strongest model) for every PR; money and auth designs get a design review before code.
- **The owner** (Ahmad) decides money, legal pages and promises, sign-in rules, permanent deletion, production switches and anything irreversible; asked at once (part 13). Looks, layout and screen words are the controller's, except legal pages and promises (UI-TRUST-1223).

## 1. Measure where time is lost before changing anything

From real sources, never memory: rework rounds per PR and their kind; CI red rate on PR runs and on merge-queue runs separately (a burst on the queue is not a queue problem); PR lead time (median, p90); open rows by status from the count script.

Baseline 2026-12-16 (ebda-store): 5 of 6 review BLOCKs were catchable locally (unit test, guard test, PR body section, startup budget); each costs ~16 min of CI, a fresh review and a hand-off; lead time median 4 h, p90 19 h; 12 of 40 PR CI runs red; queue failures were one burst (Security Audit) and clean after; heavy local runs queued behind one host lock for 20+ min and the loaded Mac produced false startup-budget failures.

## 2. Cheap preflight on the machine, heavy tests on CI (builders)

Before every push, on the local machine, ONLY the cheap set (seconds to ~2 min):

1. related tests for the changed files ("no test files found" is not a pass; say so),
2. the REPO-WIDE guard tests, always (they scan the whole tree, so "related" never selects them; skipping them is how a PR passes PR CI and is ejected by the merge queue),
3. the PR body section check.

Then push at once as a **draft PR**. CI (free hosted runners on public repos, many jobs in parallel) runs the heavy suites: full unit, the production-runtime suites, builds, the startup budget. The builder fixes until green, then marks the PR ready. The PR body carries `## Preflight` (commands + pass counts). Not in the pre-push hook (it stays light).

## 3. Review only a green, ready head (controller)

Order: wait for CI at head H -> red = stop and hand the red checks to the builder (no review spent) -> green = independent review at H -> stamp only if the review approved H and H is still the head -> merge gate -> merge queue. A head that moved = new chain. When only labels or the PR body changed, the approved review at the same head is reused.

## 4. One chain per PR, in parallel

A chain refuses to start while another runs on the same PR. Chains run per PR in parallel, never queued one after another in one runner (a red PR must not hold a green one).

## 5. Land before launching more, but never hold urgent work

There is no cap on open PRs (NO-CAPS-1222, which supersedes CAP-P1-1216); the real limits are CI runner slots and host load. `new-task-worktree.sh` has no limit by default (`OS_OPEN_PR_CAP=1000`); a repo that needs one for a while sets a lower value. Merging what is ready still comes before opening more. Build in groups (one PR per group of rows); split a group when one part needs a stricter review (money, auth) so the rest is not held by it.

## 6. The controller fixes paper failures itself

A failure that is only about the PR text or labels (missing body sections, a required label the owner already approved as standing) is fixed by the controller in one edit, then checks are re-triggered (close + reopen re-runs every workflow with the new body; a plain re-run reuses the old event payload). Never send it back to a builder: it costs a whole round and the code under review did not change.

## 7. Verification stays ahead of merges

The evidence verifier moves merged rows the moment the live commit contains them; the browser verifier takes only what truly needs a browser, a real send or a real order. A row with any part still open is PARTIAL (evidence for the done part in the cell), never "verified". 2026-12-16: the evidence verifier moved 70 -> 36 merged-not-verified rows in about an hour.

## 8. Triage open findings against main before building

Before a builder takes a finding, the evidence verifier checks it against current main: fixed and live -> closed with evidence; partly fixed -> PARTIAL; still open -> annotated with the likely files. Stale findings are pure builder waste (2026-12-16: two "open" items in one builder's queue were already done on main).

## 9. Change method after repeated rounds

Two review rounds of the same kind on one PR = stop patching. Write a one-page design with a table of every case and the expected result, get it reviewed (strongest model), then code it with one test that walks the whole table. For money: re-use the ordinary code path instead of a parallel one ("re-post the original, then book each refund the normal way" matches a control order by construction), and give every reader of a shared record ONE helper ("the standing sale entry") instead of fixing readers one review at a time.

## 10. Live tests with real money

Prove the refuse paths first (wrong amount, wrong recipient, duplicate reference) with a real receipt; nothing is credited, so nothing needs undoing. Never loosen a production safety limit (dual control, thresholds) to make a test pass. An external money fact is held for a person, never rejected outright (record, clamp, alert); the merchant must be told why it is held. A test entry left pending is closed by the operator with a written reason. Every live test records: what the user saw, what the books show, what stayed unchanged.

## 11. Visual changes: side-by-side, then the controller's OK

Before/after at phone and desktop width, in Arabic and English; the maker looks before the merge, and the controller approves at once, with the PR number recorded. Independent review and green checks stay. The owner is not asked and gets no picture pages (UI-TRUST-1223). The build for screenshots is a production build (dev mode can fail to hydrate).

## 12. Alerts are triaged, then the alert source is fixed

A false alert (a PR head reported as "main", a superseded head, a check that hides its own error) is answered once and then fixed at the source so it stops costing attention.

## 13. Ask the owner at once

Anything only the owner can decide is asked the moment it appears, with a recommended option first, never parked in a list while the owner is present. Their answer is recorded (decision id + quote) in the same step.

## 14. The ETA is computed

An ETA names which numbers are measured (counts from the script, merge and close rates) and which are assumed (PRs per group, rounds per PR), and is re-measured at least daily.

## 15. Record every change of method

Every change of method lands here (foundation first), in the decisions log, and in the agents' memory in the same step, so the next session starts optimized.

## 16. Every commit carries the session trailer

Every commit an agent makes ends with its session trailer (`Claude-Session: …`). The merge gate refuses a sensitive-path PR whose head commit lacks it (reviewer != author cannot be proven), and adding it later costs a push, a CI run and a fresh review.

## 17. An approved PR that waited is brought up to date before the stamp

A PR that sat approved while main moved can fail fresh checks for reasons that are not its own (baselines, migration numbers, budgets). Merge main into it (merge commit with the trailer, never a force-push of a reviewed branch), let CI run, review the new head, then stamp. Keep approved PRs moving into the queue so they do not age.

## 18. Show the error before guessing the fix

When a check fails without saying why, the first fix makes it say why; the real fix comes after. 2026-12-16: the deploy check's hidden error looked like a missing token permission (which would have meant changing a secret); once printed it was a wrong query field. A guessed fix of the same query was then blocked by review because it guessed the data shape too.

## 19. Budgets have headroom; a flaky queue-only test is a finding

A size or time budget that sits exactly at main's current value fails every PR by a few bytes; keep explicit headroom (recorded with the owner's decision) and keep the check that matters for users (startup time) strict. A test that runs only in the merge queue and fails intermittently (timing gates, races) ejects good PRs: open a finding, make it deterministic, and have it print the server's answer.

## 20. Cost stays bounded by design

Every feature that stores or computes per store has a per-plan cap applied to all stores (existing and new), measured usage, and a projected cost per 100 stores; the platform bill is reviewed against those projections. A store over a cap keeps its data and stops growing until it upgrades.

## 21. When code runs out, verify; stamps come from verdicts (OPTIMIZE-1221)

(a) When most open rows lack a live check rather than code, put agents on verification: one at a time in the signed-in browser, the rest evidence-only. More builders add nothing then.
(b) The reviewer appends one line, `repo pr fullsha verdict section money`, to a verdicts file. A controller script stamps an APPROVE whose `money` field is no; a money verdict waits for the owner's native approval and is never stamped by a script.
(c) CI proves that the test files a PR changed actually ran, so a test that is skipped, filtered out or never collected cannot count as evidence.
(d) A Worker's gzipped bundle that reaches 95% of its budget produces a warning annotation and a job-summary line on every PR that shows the size and the headroom; the blocking check at the budget is unchanged.
(e) Foundation releases are batched: merged changes wait in `changelog.d` and one release carries several of them, instead of one release per change.

## Cycle tools: less asking, never idle or lost (RETRO-1222)

Scripts in `os/ops/` (each has a test in `os/ops/tests/`, or `os/ops/lib/__tests__/`):

- `stamp-carry.sh` carries an APPROVE to a moved PR head when the delta (old approved head to new head) touches no path on `lib/risk-paths.list` (money, auth, migration, workflow, deploy config, dependencies, assistant capabilities, tests and tool settings, the gate and approval tools) and none on the store's `scripts/ci/deploy-change-paths.json`, read live. It fails closed and defaults to a dry run; `--apply` posts one "APPROVE (carried)" comment and logs a line. Because the repos are public, only comments and reviews by an author listed in the POLICY line `review.trusted` count (never the builder bot). The approval is a comment that holds nothing but `APPROVE head=<sha>` and, optionally, the fixed evidence block described in `lib/approval-verdict.sh`; remarks go in a separate comment before it. Any other trusted comment or review after the approval, a standing "Request changes" review, or an edited trusted comment refuses. An old sha passed by the caller is only a cross-check and never replaces that lookup. The approved sha must be an ancestor of the new head (GitHub compare status `ahead`), so a rebase or force-push never carries.
- `ap.sh` prints one numbered digest of the pending approvals (deduped, older than 48 h marked expired) with the exact approve command for each. It reads the approvals queue file only, approves nothing and never opens the approval store.
- `cycle-status.sh [--telegram]` prints one status block per cycle: register open rows, register drift (exit 1, also when the register check did not finish), merge-queue entries, open PRs red/green/pending, CI runs of dead commits, PRs that conflict with main or have no CI run (`pr-stuck.sh`; GitHub starts no CI on a conflicting PR), running agents, liveness, and what waits on the owner. Agents report at milestones only.
- `heartbeat.sh <session> <role> [note|done]` at every step (together with the push) and `liveness-check.sh`, which lists agents silent for more than 15 minutes and any required lane (builder, browser verifier, evidence verifier, reviewer) with no live agent for more than 10 minutes.
- `policy-get.sh [--ask <class>]` reads the machine-readable policy block inside the owner's one rule source; an unknown class asks.

Proposals for the owner, not done here: run `cycle-status.sh` from a launchd job every cycle; add `liveness-check.sh` to the controller loop; wire `agents-sync-check.sh` into the Stop hooks.

## 22. Batched queue, quick PR lane, wide team (MERGE-BATCH-1221, CANON-NOW-1221, MORE-HANDS-1221)

(a) **The merge queue batches.** Up to 5 PRs are built and merged in one queue run. The minimum group is 3, but a lone PR waits only 5 minutes for company and then merges alone (Ebda's first batching attempt was reverted because a lone entry sat 65 minutes). N approved PRs then land in about N/5 queue runs instead of N.
(b) **Quick checks on a PR, the full suite once in the queue.** A PR push runs lint, type check, affected unit tests, the repo-wide guards and the bundle-size check. The slow lanes (browser end-to-end, tap-target sizes, first-shop journey) run only on the merge queue, which tests the exact combined code that will land. A required check must still report on PRs, so zero checks is never green.
(c) **AI review runs once per PR,** when it is marked ready. It runs again only on a re-review label, or on every new head while a money/auth label is present. The independent reviewer's verdict on the exact head remains the gate.
(d) **Width over waiting.** When the queue batches, throughput is set by how many PRs are green and approved at once. So run several builders, and include builders that only fix reds. Run the reviewer as a loop that reviews every new head the moment its CI completes. Approved PRs go to the gate as soon as they are stamped and are never held for a batch. Keep the host load under about half of the level where the machine stalled (Ebda: stalled at load 35; builders run no suites locally).
(e) **The ETA counts queue runs, not PRs:** (open PRs ÷ batch size) × median queue run, plus the time to fix the reds. Re-measure it with the pipeline script (`ops/pipeline-measure.mjs`) one week after any change to (a)–(c).

## 23. Roles and how each works (TEAM-WAY-1221)

(a) **Controller.**
- Records every owner answer as a decision and moves the register row in the same step.
- Batches owner decisions, at most 4 questions per ask.
- Never leaves a builder idle.
- Sends each stamped PR to the merge gate at once.
- Writes a checkpoint to its handoff; handoff-lint enforces it at Stop.

(b) **Builders.**
- Re-check the item against main first: an item already done is closed with file:line evidence, not rebuilt.
- Plan, then write a test that fails without the change, on the production runtime.
- One worktree and one draft PR per group, pushed by a bot identity so the owner can approve natively.
- Run no suites on the shared host; CI runs them, and the builder fixes its own reds.
- Edit with file tools; a blocked command is stopped and reported, never reshaped.
- Spare builders fix other PRs' reviewer blocks.
- No fixed number (NO-CAPS-1222): one builder per independent piece of work, never two on the same files. The real limits are CI runner slots and host load (stay under about half the load where the host stalled).

(c) **Reviewer.**
- Never the author.
- Loops: reviews each new head once its CI completes and appends one verdict line per head.
- A script stamps non-money approvals.
- Money, auth and destructive changes need the owner's recorded word plus an approval comment naming the exact head.
- A moved head is a new review.

(d) **Verifiers.**
- As many as there are items to prove (NO-CAPS-1222).
- The signed-in browser is used by one agent at a time, because browser selection is shared; the others use HTTP, API or database reads, or a headless browser.
- Evidence verifiers prove merged items on the live system with commands anyone can re-run, read-only, and check every deploy.

(e) **Visual changes.**
- Foundation first, then a design-skill pass.
- The maker looks at before/after screenshots (phone and desktop, every language) and the controller approves before merge (part 11).
- A change with no visible difference is approved on its tests.

(f) **Cost.**
- Rarely used code is loaded on demand.
- A bundle warns at 95% of its budget, and the budget is never raised to pass.
- The platform bill has a cap per 100 tenants.

(g) **Done.** The register count script reports zero open rows other than deferred, papers-blocked or calendar-waiting ones.

## 24. One rule source for every agent; lessons become proposals (ONE-WAY-ALL-AGENTS-1222)

(a) Every agent works from ONE rule source: the owner's global instruction file. It is never forked by hand. Each agent gets it in one of three ways:
   - **Byte-exact render:** the AGENTS.md copies, via `os/ops/sync-agents-md.sh`.
   - **Pointer plus a generated block:** Hermes/Ember's persona file, between `ONE-WAY:BEGIN/END` markers, via `os/ops/render-rules-block.sh`.
   - **Rules file put into the prompt:** the cloud hands read `HANDS_RULES_FILE`, made with `render-rules-block.sh --body`. They place it after the finding fence and before their own rules, which win on conflict. The file is operator config: rule text never enters this repo.
(b) `os/ops/agents-sync-check.sh` reports drift across every copy. It is a dry run by default; `--apply` re-renders. It exits 1 on:
   - a stale render or block;
   - a missing pointer;
   - a dispatcher that drops user settings;
   - a source over the always-loaded byte cap;
   - a lower file or a script default that sets another value for a rule of the source (`os/ops/rules-contradiction-check.py`: agent, verifier and PR caps, merge route, runners, who is asked, stamp carrying);
   - a source that changed since its last record (`--record <DECISION-ID>` stores its hash with the id behind the change; `--apply` never does).

   It exits 3 when a part could not be checked (a renderer, the scanner or the record failed). "The tool failed" is never reported as a match or as drift. The scripts under it follow the same rule: exit 1 is a difference that was found, exit 2 is a failure.

   A report-only Stop hook runs it at the end of every session (the scan is reused for up to 30 minutes); the weekly `drift-watch.sh` runs it fresh. A true repo-specific override carries `<!-- rules-allow <rule>: reason -->`. The scan prefers silence to false alarms, so a clean run does not prove that no conflict exists.

   `os/ops/hooks/protect-global-rules.sh` is opt-in: it denies hand edits of the generated copies, and an edit of the source without a recorded decision id. It covers the edit tools only; the hash record finds a change made any other way. The owner switches it on with `os/ops/install-hooks.sh --with protect-global-rules`.
(c) Lessons are mined from signals that carry them, not only from tool traces. `os/ops/lesson-digest.sh` writes them weekly as proposals, each with an evidence pointer, a target layer and an enforcer (or "stated-only"). It has no LLM and no network, and its output stays local. Sources:
   - what the owner typed in sessions (headless briefs excluded);
   - the private decisions log;
   - reviewer BLOCK verdicts;
   - unindexed memory lessons;
   - instincts seen in 2+ projects.

   Only an approved proposal is written into the rule source, with its decision id; the renders then carry it to every agent.
(d) Nightly learning jobs run under `caffeinate -i`. A job fired in a short maintenance wake no longer sleeps with the Mac halfway through: 2026-12-21's extractor ran from 06:00 to 14:47 for that reason. The extractor's model call is bounded and kills its whole process group. Its digest samples evenly across each session instead of reading only the first 200 lines.

## 25. Lessons become checks (LEARN-1222)

A lesson counts only once something applies it. Each line below says what does, or says "stated-only". A new check starts as a warning and is tightened only after it has proved quiet on clean work.

| Lesson | Rule | Applied by |
|---|---|---|
| The same fix was built twice | Before building, search the main branch, the open PRs AND the merge queue for the files you mean to change | warning: `ops/pr-overlap.sh`, run by the pre-push gate and by `new-task-worktree.sh` |
| The record of work and decisions fell behind | The register and the agent memory are updated in the same step as the change | register drift is reported by `os/ops/cycle-status.sh`; memory is stated-only |
| Merged work sat unproven until the owner asked | One verifier always owns the merged-but-unproven rows, until each is proven or has a date | the count and the oldest age are a line of `os/ops/cycle-status.sh`; who owns them is stated-only |
| A change was right for new records and wrong for stored ones | A data step or backfill is tested on rows that existed before it; "unknown" is not by itself a safe value | warning: `ops/backfill-test-guard.mjs` (the test names the step with `EXISTING-ROWS:`), run by the pre-push gate |
| Two PRs that were each fine broke a rule together | PRs that rely on the same fact are reviewed together and get a merge order | stated-only (`pr-overlap.sh` sees shared files, not shared facts) |
| One repo's merge gate was used for another | Use the repo's own gate wrapper | stated-only |
| The owner was told something that was not so | Check names and results before reporting; correct a wrong report at once | stated-only |
| A mock-up was nearly shown as the result | Before and after pictures come from the real branch | stated-only |
| A batch of pushes held up the merge queue | While the queue waits for runners, hold pushes and release a few at a time | stated-only |
| Finished agents waited for work | Keep a written next-work list; an agent that waits also holds a local task | `os/ops/liveness-check.sh` reports an idle lane; the list is stated-only |

## Ebda wiring (enforcers, constitution rule 2)

| Part | Enforcer | State |
|---|---|---|
| 2. Cheap preflight + repo-wide guards | ebda-store `scripts/ci/preflight.sh` + PR body check requiring `## Preflight` (warn-only first) | being added (2026-12-16) |
| 3, 4. CI-first chain, same-head stamp, one chain per PR | `os/ops/pr-chain.sh` | added with this change (controller script, not yet in CI) |
| 5. No open-PR cap (NO-CAPS-1222) | `os/ops/new-task-worktree.sh`, `os/config/os.env`, `os/tests/open-pr-cap.test.sh`; `os/ops/rules-contradiction-check.py` reports a default that brings a cap back | default 1000 = off (2026-12-22) |
| 21 (a-d) | controller script `ebda-auto-stamp.sh` (+ test); the CI check that changed test files ran; the bundle-budget warning at 95% in `scripts/ci/worker-startup-budget.mjs` (with a threshold test) | being added (2026-12-21) |
| 22 (a) | ebda-store repo ruleset `ebda-store-merge-queue` (merge_queue: min 3, max 5 merge, build 5, wait 5 min), set 2026-12-21 | enforced by GitHub |
| 22 (b, c, e) | ebda-store `ci.yml` merge_group-only lanes, `.github/ai-review/target.mjs` + `tests/unit/pr-target-retired.test.ts`, `ops/pipeline-measure.mjs` (store#1641, #1647) | being added (2026-12-21) |
| 24 | `os/ops/agents-sync-check.sh` + `os/ops/lib/__tests__/agents-sync-check.test.sh` (Stop hook, report-only); `os/cloud/hands/test/rules-section.test.mjs`; launchd `lesson-digest` | added with this change (2026-12-22) |
| 25 | `ops/pr-overlap.sh`, `ops/backfill-test-guard.mjs`, `os/ops/unproven-rows.py` with `os/ops/tests/pr-overlap.test.sh`, `test/backfill-test-guard.test.ts`, `os/ops/tests/cycle-status.test.sh` | warnings and a report line (2026-12-22); a product gets them with its next foundation pin |
| 1, 6-15, 22 (d) | controller procedure (`loop/LOOP.md`), agent memory `feedback-delivery-flow-optimized-flow-opt-1` | stated-only |

Decisions: FLOW-OPT-1-1216, CAP-P1-1216, HEAVY-ON-CI-1216, VERIFIER-2-1216, ASK-AHMAD-AT-ONCE-1216, OPTIMIZE-1221, MERGE-BATCH-1221, CANON-NOW-1221, ASAP-1221, MORE-HANDS-1221, NO-CAPS-1222 (supersedes the numbers in CAP-P1-1216, VERIFIER-2-1216 and MORE-HANDS-1221), ONE-TRUTH-1222 (DECISIONS.md).
