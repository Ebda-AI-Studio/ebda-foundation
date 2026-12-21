# Ebda OS hands

The part of Ebda OS that writes fixes (Amendment A + A.1). The brain (`os/cloud/brain/`) notices, classifies and queues;
the hands pull a batch, fix each job with Claude Code headless, open PRs, report every outcome back, and exit. Nothing here
runs on GitHub Actions: Actions minutes are for CI only.

## HANDS-COORD (2026-11-10: the AI OS is the primary DevOps operator, Ahmad the human backup)

- **PRs only.** The hands never merge and never deploy. `lib/policy.mjs` `HANDS_MAY_MERGE = false` is checked in `lib/job.mjs`
  step 10 before the merge gate would run; flipping it is a reviewed code change. The class/diff/gate merge code below stays
  (tested through a test-only `allowMerge` context flag that `lib/run.mjs` never sets) for the day Ahmad decides otherwise.
- **Controller leases.** A session or Ahmad working in a repo runs `os/ops/controller-lease.sh claim <owner/name> [min]`
  (max 240, renew by claiming again; `release` when done). The brain hands out no job for a leased repo, and the hands re-read
  `GET /hands/leases` before touching it. Leases unreadable = skip (fail closed).
- **Open PRs.** After Claude's change is known and before anything is pushed, `gh pr list` is read; a change to a file another
  open PR already changes is dropped (`could_not_fix`, nothing pushed). Listing unreadable = nothing pushed. A PR repair may
  change the files its own PR already changes, whoever else changes them too.
- **Money / auth / deploy config / production data** (`SENSITIVE` + `DESTRUCTIVE` in `lib/policy.mjs`) are never worked on
  without an explicit `proceed` answer: the job becomes one Telegram question for Ahmad instead.
- **Caps and the kill switch.** Per-day: `URGENT_RUNS_PER_DAY`, `HANDS_MAC_JOBS_PER_DAY`, `HANDS_DAILY_BUDGET_USD`,
  `HANDS_OPUS_JOBS_PER_DAY` (brain vars). Kill switch: `HANDS_HALT=1` (committed default) or `POST /api/halt` from the dashboard.
- **Dry run on a real finding:** `node run-batch.mjs --dry-run --fixture fixtures/ebda-semgrep-main-red.json` (Semgrep red on
  ebda-store main, 2026-11-10): one PR, never merged; the auth variant is a question.

```
brain cron 21:30 UTC (nightly, 1/day) ─┐                          ┌─ GET  /hands/runs/:id      (the batch)
brain urgent dispatch (≤3/day, 1 at a  ├─► provider.start(batch) ─► run-batch.mjs ─┼─ POST /hands/jobs/:id/outcome
time, 30-min cap)                      ┘   (container or Mac)                    └─ POST /hands/usage
Mac awake (launchd, every 30 min) ──────► run-batch.mjs --claim ──► POST /hands/claim (same usage guard)
```

## Container isolation (ruling F-I8)

- Egress is per role (ruling RR-egress-roles): Claude reaches only `api.anthropic.com` through the root-run proxy; the install / test / format commands get a proxy with NO allowed host plus a local npm registry mirror that forwards GET/HEAD only (publish, dist-tag, unpublish are refused). The hands' own `git` / `gh` run as root outside the proxies. Residual and the `ptrace_scope` check: rulings RR-GH-exfil and RR-ptrace in `docs/RULINGS.md`.
- Egress rules cover IPv4 AND IPv6 (`iptables` + `ip6tables`) for both unprivileged uids; the container exits 3 (and tells the brain, `lib/report-refusal.mjs`, which raises a P1) if either family cannot be locked down, unless the kernel has IPv6 disabled.
- The dependency install runs as `tester` too (the tree is handed to it first), never as Claude's uid, and the unprivileged homes (`.claude`, `.claude.json`, `.npmrc`, shell and git config, `.config`, `.npm`, `.cache`) are wiped and verified empty before and after every job, and every process of the `node` and `tester` uids is killed (by uid) and verified gone, so a postinstall cannot plant settings or hooks for the next run (N-3).
- Before ANYTHING is pushed, the base branch's workflows are checked for secrets a PR could reach (`merge_gate.py secrets-exposure`, fails closed); a hit is a question, no push, no PR (I-8). Auto-merge also needs `merge-gate.sh --hands` (added by the hands to every gate command): it refuses, exit 2, while a PR-triggered workflow exposes a secret other than `GITHUB_TOKEN` to PR code (a job gated to push events is fine) (I-8).
- Claude Code runs as `node`; the repo's test / format commands run as `tester` (`HANDS_TEST_USER`), so they cannot read Claude's memory or `/proc`.
- Hands PRs run each repo's own CI; checked 2026-11-09 (ebda-store, ebda-whatsapp, ebda-foundation workflows): no workflow exposes deploy secrets to `pull_request` events; the only `secrets.*` on PR-triggered files sit in notify jobs gated to push-to-main.
- Dependency fixes (I-9): only a version bump of an existing dependency to a plain semver range; a new package, URL/git spec or non-registry lockfile host is a PR + question. `lint` / `format` are not pre-approved (M-1).
- `pr-stuck` jobs (ruling F-I5) work on the PR's own same-repo head branch and push a fast-forward to it; they never merge.

## Per job (sequential, one at a time)

1. **Usage guard** (`lib/usage-guard.mjs`, Ruling I-4): read the weekly Claude usage; refuse when it is unknown or at /
   over the threshold (the stricter of the hands threshold and the brain's `USAGE_WEEKLY_THRESHOLD_PCT`). A threshold
   that is not a finite number 1..100 on either side (empty, typo, placeholder) refuses every job: fail closed (I-1).
   A refusal reports `skipped_usage` for this job and every job after it (the brain re-queues them) and ends the run.
   Sources, freshest wins, rules ported from `os/ops/lib/usage_sentinel.py`:
   - `claude-cli`: the `rate_limit_event` the Claude Code CLI prints in `--output-format stream-json`. Measured on CLI
     2.1.317 (2026-11-06): `rate_limit_info.unifiedWindows.seven_day.utilization` is a fraction (0.96 = 96 %), `resetsAt`
     in epoch seconds. Before the first job a one-turn haiku probe reads it; every job's own Claude run refreshes it.
   - `manual` (`$USAGE_STATE/manual.json`, `usage-sentinel.sh calibrate`, ≤ 1 h) and `snapshot` (statusline
     `~/.claude/usage-snapshot.json`, ≤ 15 min): Mac only.
   - The brain's stored report is never read back (an echo would keep a stale number "fresh" forever).
2. **May we work on it?** (`lib/policy.mjs`): destructive / irreversible classes (deletes, prod data writes, purchases,
   secrets, billing) need an explicit `proceed` answer; otherwise nothing runs. A repo without hands config → nothing runs.
3. **Work tree** `<workdir>/<jobId>/work`: shallow clone of the default branch; the base sha is recorded BEFORE Claude
   runs. In the container it is chowned to the sandbox user.
4. **Claude Code** headless (`claude -p … --output-format stream-json`) in the work tree, capped (urgent 30 min,
   nightly 45 min, and the run cap). Prompt (`lib/prompt.mjs`): the finding is fenced as untrusted data; Claude never
   commits, pushes, deploys, touches secrets or changes how tests run. Permissions (`claudePermissionArgs`): Mac =
   `acceptEdits` with `Read/Edit/Write(./**)` (the checkout only), `Glob`, `Grep` and the repo's own test command;
   container = `bypassPermissions` as the unprivileged sandbox user. Both deny edits to `.git/**`, `.github/**`, `.env*`,
   test configs and `package.json` (allowed for dependency bumps only). The permission rules are a first line; the diff
   check (step 9) enforces the same rule on what actually changed.
5. **Commit tree** `<jobId>/commit`: a FRESH clone of the same base sha, made after Claude. Its `.github/workflows` is
   copied to `<jobId>/base-workflows` before anything is applied: the merge gate derives required checks from that
   pristine copy, never from the edited tree (S3).
6. **What changed**: a byte comparison of the work tree against the fresh clone (`lib/tree.mjs`, plain file reads that
   never follow symlinks: the parent dir must still resolve inside the tree, the file is opened `O_NOFOLLOW` and must
   be the inode the walk saw, so a swap by a leftover process is refused (N-2); `.git` and `node_modules` skipped;
   ignored files dropped by the CLEAN tree's rules). Symlinks, special files and files over 5 MB are refused. git is never run in the work tree after Claude (S1).
7. The repo's own `install` + `test` commands (per-repo config, argv arrays, no shell) in the work tree, as the sandbox
   user, with an allowlisted env (no credential at all).
8. **Lint / format classes**: the base version of every changed file is written back and the repo's `format` command is
   run on exactly those files; the result must equal Claude's version byte for byte, else no auto-merge.
9. **Secret scan** of every changed file + the PR title/body: built-in patterns always, gitleaks (pinned in the image)
   when installed. A hit blocks the push (`could_not_fix` + question; the secret is never echoed).
10. The changes are applied to the commit tree; `git add -- <paths>` (explicit), commit, the tree must be clean
    afterwards, push, `gh pr create`. Every hands git call: `core.hooksPath=/dev/null`, `core.fsmonitor=false`,
    `credential.helper=`, `protocol.file.allow=never`, `GIT_CONFIG_NOSYSTEM=1`, an empty `GIT_CONFIG_GLOBAL`.
11. **Merge rule** (bound to the ACTUAL diff, I-2/S2): merge ONLY when the job is `auto-when-gate-green`, its kind is
    pre-approved, AND every changed path fits that kind's allowlist (`lib/diffcheck.mjs`): docs → `*.md`/`*.mdx`/
    `docs/**`; dependency/CVE bumps → manifests + lockfiles, `package.json` only when nothing but dependency fields
    changed; tests → test files only; lint/format → any path, only when step 8 verified it. No changed path may be
    protected (`.github/` incl. CODEOWNERS, `CODEOWNERS`, `.husky/`, `.env*`, wrangler config, migrations, Dockerfile,
    `.gitattributes`, `.npmrc`, and agent instructions: `CLAUDE.md` / `AGENTS.md` / `GEMINI.md` at any depth,
    `.claude/`, `.agents/`, `.cursor/`, `.codex/`, `.cursorrules`, …), listed in the repo's `protectedPaths` (the
    foundation repo: `os/**`, also automatic when the slug equals `OS_REPO_SLUG`), named by the hands' own repo
    commands (e.g. `scripts/ci-test.sh` in `test`), sensitive or destructive by name, or define how tests run
    (`package.json` scripts, test configs, `tsconfig*`, `Makefile`, …). An auto-merged edit to an agent-instruction file
    would steer every later hands run, so those are always a question (N-1). The
    repo needs a `mergeGate` command, the commit tree must still be clean, and the gate (`os/ops/merge-gate.sh`, run
    from the image with `--workflows {base_workflows}`) must exit 0. Anything else: `pr_opened` with a `question:` note
    and the brain sends ONE review question. The gate may overrun the job cap by up to 60 s (it needs a few polls).
12. Report the outcome (`merged | pr_opened | could_not_fix | timed_out | skipped_usage`) and the usage reading. The job
    dir is removed; a crash is swept on the next start (`job_*` dirs only) and on SIGTERM/SIGINT.

### Credentials (S1/S4)

| Credential | Who gets it | How |
|---|---|---|
| `GH_TOKEN` | `git clone` / `fetch` / `push` | per-job `GIT_ASKPASS` helper in a root-only private dir, token in that one process's env |
| `GH_TOKEN` | `gh pr create`, the merge gate | that one process's env, cwd = the private dir, `--repo` explicit |
| `CLAUDE_CODE_OAUTH_TOKEN` | Claude Code (container) | file descriptor 3 (`CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR=3`), never its env; `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1` |
| none | the repo's install / test / format, Claude's own tools | allowlisted env (`PATH`, locale, `TMPDIR`, `HOME`, …) |

Container: the hands run as root and every untrusted command runs as `node` through `setpriv`, so it cannot read the
hands' `/proc/<pid>/environ`, the askpass dir or the commit tree. **Mac residual** (Ruling 4b-5): no second user, so a
same-uid process (the repo's tests, which Claude may have edited) could read `OS_SERVICES_ENV` or the hands' env; the Mac
keeps Claude to file tools in the checkout plus the test command, and a fix that touches test-defining files is never
merged. Until the container path is live, the Mac runner is pointed only at repos whose findings carry NO third-party
text (no advisory bodies, issue or PR text from outside): the exposure is `ps eww` / `OS_SERVICES_ENV` to same-uid
code. `CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR` comes from the CLI's own env list (2.1.317); it is NOT VERIFIED with a
real token until the first container run (a wrong guess fails loudly: every job `could_not_fix: claude failed`).

## Files

| Path | What |
|---|---|
| `run-batch.mjs` | CLI: `--run <runId>` (container), `--claim [--max N]` (Mac), `--dry-run --fixture <file>` |
| `lib/job.mjs`, `lib/run.mjs` | one job end to end; the sequential run loop |
| `lib/usage-guard.mjs`, `lib/policy.mjs` | the two refusal rules (usage; merge/destructive) |
| `lib/config.mjs` | per-repo config (`os/config/hands.example.json`), from `HANDS_CONFIG_FILE` or `HANDS_CONFIG_JSON` |
| `lib/exec.mjs` | spawn without a shell, cap kills only the process group it started; a cap of 0 = already expired; `fd3` for a secret |
| `lib/tree.mjs`, `lib/git.mjs`, `lib/diffcheck.mjs` | work-vs-fresh-clone diff; git/credential/sandbox hygiene; per-kind path allowlists + secret scan |
| `claude-cli/` | `package.json` + `package-lock.json` pinning Claude Code by version and sha512 integrity (`npm ci` in the image) |
| `lib/dry-run.mjs`, `fixtures/batch.json` | scripted leaves for `--dry-run` (no network, Claude, git remote or gh) |
| `providers/` | `cloudflare-sandbox` (default from Task 7), `mac-local` (pull-only), `github-actions` (disabled); `index.mjs` selects by `HANDS_PROVIDER`. Worker-compatible: the brain bundles them. |
| `providers/mac-local.sh`, `providers/launchd/com.ebda.os.hands-mac-local.plist` | Mac runner + launchd template (installed by Task 5) |
| `Dockerfile`, `entrypoint.sh`, `Dockerfile.dockerignore` | the container image (context = `os/`) |
| `scripts/check-dockerfile.mjs` | engine-free Dockerfile checks (CI) |

The container side of `cloudflare-sandbox` is `os/cloud/brain/src/hands-container.ts` (`HandsContainer` DO): one
instance per lane (`hands-nightly`, `hands-urgent`), 409 when busy (recorded by the brain as a failed run), credentials
passed as env at start, the cap state + a 1-minute alarm are written BEFORE the container starts; the alarm keeps the
instance alive and destroys it at cap + 5 min.

## Providers

| `HANDS_PROVIDER` | Starts | Notes |
|---|---|---|
| `stub` (committed default) | nothing | records the run only; stays until Task 7 |
| `cloudflare-sandbox` | one container per batch | brain nightly cron + urgent dispatch only; needs the Task 7 containers block, else every start is a recorded failed run |
| `mac-local` | nothing (pull-only) | the Mac claims queued nightly work; urgent jobs are queued for it with one message |
| `github-actions` | a `workflow_dispatch` | refused (stub) unless `HANDS_GITHUB_ACTIONS_ENABLED=true` + repo + workflow + token; no workflow ships. Do not enable: Actions minutes are CI only. |

A provider that throws never aborts the brain tick: the run is recorded `failed`, the jobs stay queued, and an urgent
job retried this way counts toward the 3/day cap (then goes to tonight's batch with one message).

## Frugality (Workers Paid included: 25 GiB-h memory, 375 vCPU-min active CPU, 200 GB-h disk per month)

Instance `standard-1` (1/2 vCPU, 4 GiB, 8 GB disk; `basic` at 1 GiB is too small for Claude Code + `npm ci` + tests,
inferred). Memory and disk bill on provisioned size while running; CPU on active use only (Cloudflare docs, 2025-11-21).
Rates: $0.009 per GiB-h, $0.0012 per vCPU-min, $0.00025 per GB-h. All figures below are ESTIMATES, not measurements.

| Run | Wall time | Memory | Active CPU (~30 % of 1/2 vCPU) | Disk |
|---|---|---|---|---|
| Typical night (3 jobs × ~12 min + ~2 min boot/probe) | ~40 min | 2.7 GiB-h | ~6 vCPU-min | 5.3 GB-h |
| Worst night (90-min run cap) | 90 min | 6 GiB-h | ~14 vCPU-min | 12 GB-h |
| One urgent run (30-min cap + boot) | ≤ 35 min | ≤ 2.3 GiB-h | ≤ 5 vCPU-min | ≤ 4.7 GB-h |
| Month, typical (30 nights + ~2 urgent) | ~21 h | ~86 GiB-h (61 over → ~$0.55) | ~190 (inside 375) | ~170 GB-h (inside 200) |
| Month, worst (90-min nights + 3 urgent/day) | ~97 h | ~390 GiB-h (~$3.30 over) | ~870 (~$0.60 over) | ~780 GB-h (~$0.15 over) |

Memory is the binding limit: the included 25 GiB-h cover ~6 h of `standard-1` a month (~12 min a night). An empty queue
starts nothing. Egress (clones, npm) is not estimated here. GitHub Actions minutes used by the hands: 0.

## Develop

```bash
cd os/cloud/hands
npm ci
npm test                                              # vitest, every leaf mocked
npm run dry-run                                       # fixture walk end to end, no network
npm run lint:dockerfile                               # engine-free Dockerfile checks
```

CI: job `hands` in `.github/workflows/ci.yml` (only when `os/cloud/**` or `os/config/hands.example.json` changes on a
PR; always on main). It builds no image.

Optional local image build (needs an engine; nothing is pushed): `docker build -f os/cloud/hands/Dockerfile --platform
linux/amd64 -t ebda-os-hands:local os && docker run --rm --entrypoint claude ebda-os-hands:local --version`, then
`docker image rm ebda-os-hands:local`.

## Runbook (controller, Task 7; nothing here has been run)

All on the personal Cloudflare account. Never put a token or id in the repo or the image.

1. **Claude Code token** (long-lived, Max plan): on the Mac, `claude setup-token` and copy the printed token. Then
   `cd os/cloud/brain && CLOUDFLARE_ACCOUNT_ID=$OS_CF_ACCOUNT_ID npx wrangler secret put CLAUDE_CODE_OAUTH_TOKEN --config wrangler.deploy.jsonc`.
2. **GitHub token**: one fine-grained PAT per org the hands work in (resource owner = that org), repository access =
   only the repos listed in the hands config, permissions **Contents: read and write** + **Pull requests: read and
   write** (+ Metadata read, automatic). Nothing else (no Actions, no admin, no secrets). Expiry ≤ 90 days, calendar the
   rotation. Store as `HANDS_GH_TOKEN` the same way. (More than one org = more than one token; until a per-org split
   exists, start with the one org whose repos are in the config.)
3. **Repo config**: write the per-repo config (shape `os/config/hands.example.json`; every repo needs its own `test`
   command; add `mergeGate` only for repos whose merge gate should be allowed to merge pre-approved classes) and store
   it: `wrangler secret put HANDS_CONFIG_JSON < ~/.ebda-os.hands.json`. Also `HANDS_GIT_NAME` and `HANDS_GIT_EMAIL`
   (the bot identity commits are authored as; use the token owner's noreply address). Add a `format` argv (with
   `{files}`) for repos where lint/format fixes may auto-merge, and point `mergeGate --workflows` at `{base_workflows}`
   (config validation rejects a gate that reads `{dir}`).
4. **Container block** in `os/cloud/brain/wrangler.jsonc` (and redeploy with `scripts/deploy.sh`):
   ```jsonc
   "containers": [{ "class_name": "HandsContainer", "image": "../hands/Dockerfile", "image_build_context": "../..",
                    "instance_type": "standard-1", "max_instances": 2 }],
   // durable_objects.bindings += { "name": "HANDS_CONTAINER", "class_name": "HandsContainer" }
   // migrations += { "tag": "v2", "new_sqlite_classes": ["HandsContainer"] }
   ```
   `image_build_context` is `os/` (relative to the brain dir), so `ops/merge-gate.sh` is in the image. Then set
   `"HANDS_PROVIDER": "cloudflare-sandbox"`. `HANDS_BRAIN_URL` is rendered from `OS_BRAIN_HOST` by `deploy.sh`.
5. **Verify**: `wrangler deploy --dry-run` passes; the dashboard shows the next nightly run with provider
   `cloudflare-sandbox`; the first run's outcomes arrive (a `failed` run with "missing secrets/vars: …" names what is
   unset). Read the container logs in the dashboard; confirm one container per night in the Containers usage page.
6. **Mac fallback**: add `BRAIN_URL` (or `OS_BRAIN_URL`), `GH_TOKEN`, `HANDS_GIT_NAME`, `HANDS_GIT_EMAIL` to `OS_SERVICES_ENV`; the Mac's
   brain token is the Keychain item `ebda-os-brain-HANDS_MAC_TOKEN`. `GH_TOKEN` = the token of step 2 plus **Actions: read** and
   **Commit statuses: read** (PR repairs read the failing log and the review status). The repo config is `os/config/hands.ebda.json` of this
   checkout unless `~/.ebda-os.hands.json` exists. `providers/mac-local.sh --check` starts nothing and names what is missing. The fallback poll
   starts the runner while the hands are armed; the launchd job (opt-in `OS_HANDS_LOCAL=1`) is for running it without the fallback.

Rollback: set `HANDS_PROVIDER` back to `stub` and redeploy; queued jobs wait, nothing is lost.


## Cost and abuse controls (audit 2026-11-09)

- **Credential tripwire (F-06).** `run-batch.mjs` refuses to start (exit 4, and a `/hands/refused` report) unless the environment holds exactly the credential its mode allows: container `api` = `ANTHROPIC_API_KEY` + `HANDS_API_SPEND_LIMIT_USD`, nothing else Claude-related; `max` = the OAuth token; the Mac = no key at all (`mac-local.sh` checks first and exits 4). `ANTHROPIC_BASE_URL`, Bedrock / Vertex / Foundry and other vendors' keys are refused in the container. The `system/init` event's `apiKeySource` must match the mode (checked when the field is present; UNCONFIRMED on 2.1.309).
- **Model API (F-03).** Claude runs with the repo's settings ignored (`--setting-sources user`, hooks off, empty strict MCP) and managed settings in the image. In the container it talks to a loopback forwarder (`ANTHROPIC_BASE_URL`): `POST /v1/messages` and `/v1/messages/count_tokens` only, our credential injected (api mode: Claude holds a placeholder), anything else (the Files API, another key) refused. Its CONNECT proxy has an empty allowlist and the brain host is not on it. `HANDS_ANTHROPIC_FORWARDER=0` reverts to CONNECT `api.anthropic.com` (NOT VERIFIED that Claude Code accepts the placeholder + loopback URL; see RR-hands-api-auth).
- **Budgets.** The price table (`lib/prices.mjs`, override `HANDS_PRICES_JSON`; defaults are estimates) turns each job's usage into dollars; `CLAUDE_CODE_MAX_OUTPUT_TOKENS` caps one response; turns and wall time as before; the run stops between jobs once it has spent the batch's `budgetUsd`. A diff over 200 files or 1 MiB is not a targeted fix. Prompt caching stays on (nothing sets `DISABLE_PROMPT_CACHING`). `--max-budget-usd` is not used (it does not cap a subscription).
- **Prompt (F-10).** A per-job random fence tag around the finding JSON, invisible and bidi characters stripped, any literal closing tag defused.
- **Usage guard (F-08).** An overage / extra-usage reading counts as 100 % (refuse). API-key runs have no weekly window; the Mac API-key mode has no dollar cap (OS-FALLBACK-2), its guards are the waste guards.

- **Meter and per-run key (money re-review).** The forwarder is the meter: every API response's real `usage` (streaming or not, cache writes split 5 min / 1 h) is priced per request with the pinned-id table and posted to the brain as it happens (`/hands/meter`) and appended to `meter.jsonl` in the workdir. Claude holds a random per-run key the forwarder requires (a local process without it gets 401); the forwarder refuses any model but the job's routed one, clamps `max_tokens`, refuses `inference_geo`, and stops calls once the job's metered spend reaches its budget (`HANDS_JOB_BUDGET_USD`, default 5, never more than the run has left). `--max-budget-usd` is passed in api mode as a second line. A job that ran Claude with no reading is flagged `claudeRan` so the brain charges the pessimistic amount.

## Mac API-key mode (OS-FALLBACK-1, phase 2)

When the Claude plan is spent, Ahmad's Telegram `/fallback on --hands` (os/ops/fallback.sh) arms `$OS_STATE_DIR/fallback/hands.armed`; `providers/mac-local.sh` then runs `run-batch.mjs` in `mac-api` mode (`HANDS_MAC_AUTH=api`):

- **Required, refused (exit 4) without them:** the Keychain item `ebda-anthropic-api-key` (or the service named by `HANDS_API_KEYCHAIN_SERVICE`). There is NO daily dollar cap (Ruling OS-FALLBACK-2, Ahmad): the tripwire lives in `lib/auth.mjs` (`billableKeyTripwire(env, 'mac-api')`); the weekly-usage reading is not used (the usage sentinel is removed).
- **Spend is recorded, not capped:** `SpendLedgerGuard` (`lib/usage-guard.mjs`) keeps a per-UTC-day dollar ledger (`$OS_STATE_DIR/fallback/hands-spend/`), never refuses a job, and charges a job that ended without a usage reading its whole per-job cap. `fallback.sh status` and the brain report the spend. Residual: with no loopback forwarder on the Mac the real key is in the claude child's env (as in the container path).
- **Only PR repairs (Ruling HANDS-REPAIR-1).** While the switch is live the brain reads the open PRs (hourly, and at most every 10 min before a claim) and hands out approved, repairable ones, newest first, two per run. `lib/pr-triage.mjs` is the one rule for brain, hands and rehearsal: same-repo branch opened by a login in `approvalLogins` (hands config), approved by one at its EXACT head (the merge gate's own check: the newest `controller/review` status on that head by an approval login is a success, its description names `session=<id>`, and its creator is a human account, never a Bot; a comment approves nothing, and GitHub's `reviewDecision` is not used because the owner account cannot approve its own PR). Right before the push the PR is read again and nothing is pushed if it is in the merge queue or its head moved; approved repairs are claimed only by the API-key Mac, never by the nightly container run, not a draft, held or queued, and either in conflict or with a check that really failed. Cancelled checks, label checks, review verdicts and baselines are never a job.
- **Asked before Claude starts ($0):** the live PR passes the triage again and is still at the approved commit; nothing it touches needs Ahmad's answer; the workflows let no PR code reach a secret; the conflict is not in a protected file, a manifest or a deleted file; the failing log can be read; the install works. **Checked before the push:** no marker left, no deleted or skipped test, no protected path, no step into money / sign-in / deletion / deploy config / production data the PR did not touch, the affected tests (`prTest`) pass, no secret in the diff. Today the secrets check refuses every PR in ebda-store and ebda-whatsapp.
- **Waste guards (`lib/waste-guard.mjs`, on only in this mode):** 2 attempts per head, 4 per PR, $10 per PR; stop when the same checks still fail; the repo's `requireLabels`; a PR that cannot be read is refused. An attempt is written to `$OS_STATE_DIR/fallback/hands-waste/attempts.json` before Claude starts. One job at a time; `jobCapMin` and `--max-budget-usd` (`jobBudgetUsd`, default 5) end a runaway job. Stopping the runner stops Claude.
- **Look before you spend:** `run-batch.mjs --dry-run --open-prs` judges the real open PRs (reads only, with the caller's gh login); `--dry-run --fixture fixtures/pr-repair.json` walks a repair offline; `--status` prints the spend in total and per PR.
- **Key handling:** read from the Keychain at spawn time and passed to the node process by inline env prefix only; never exported, printed or logged (test: `test/fallback-api.test.mjs`).
- **Unchanged:** `HANDS_MAY_MERGE=false`. A repair makes a new head, so the PR needs a new review before the drain can merge it. `HANDS_HALT=1` stays deployed; the switch lifts it for the Mac's own claims for a limited time. A STORED halt (a cost stop) is cleared by Ahmad on the dashboard only.
