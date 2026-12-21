// HANDS-REPAIR-1: which PRs become a paid repair, and one repair end to end with REAL git against a local bare repo (Claude and gh are stubs).
import { execFileSync } from 'node:child_process';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { validateConfig } from '../lib/config.mjs';
import { exec as realExec, killStarted } from '../lib/exec.mjs';
import { checkState, touchesOf, triagePr } from '../lib/pr-triage.mjs';
import { readOnly } from '../lib/rehearse.mjs';
import { runBatch } from '../lib/run.mjs';
import { SpendLedgerGuard } from '../lib/usage-guard.mjs';
import { WasteGuard } from '../lib/waste-guard.mjs';
import { main } from '../run-batch.mjs';
import { fakeGh, ghPr, reviewStatus } from './gh-fields.mjs';

const H = 'a'.repeat(40);
const OLD = 'b'.repeat(40);
const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'pr-repair-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });

describe('triagePr', () => {
  const pr = (x = {}) => ({ number: 7, head: 'feat/x', headSha: H, sameRepo: true, isDraft: false, inQueue: false, author: { login: 'owner', bot: false }, labels: [], files: ['src/a.ts'], filesTotal: 1, mergeable: 'CONFLICTING', checks: [], statuses: [reviewStatus()], ...x });
  const t = (x) => triagePr(pr(x), { logins: ['owner'] });
  const red = (name, conclusion = 'FAILURE') => ({ mergeable: 'MERGEABLE', checks: [{ name, conclusion }] });

  it('an approved conflict and an approved red check are jobs', () => {
    expect(t()).toEqual({ job: true, state: 'conflicting', touches: [], ask: false, failed: [] });
    expect(t(red('Unit shard 1/3'))).toMatchObject({ job: true, state: 'failed-checks', failed: ['Unit shard 1/3'] });
  });
  it('never a fork, a bot, a stranger, a draft, a held or a queued PR', () => {
    for (const x of [{ sameRepo: false }, { sameRepo: undefined }, { author: { login: 'dependabot', bot: true } }, { author: { login: 'owner', bot: undefined } }, { author: { login: 'stranger', bot: false } }, { isDraft: true }, { labels: ['hold'] }, { inQueue: true }, { inQueue: undefined }, { headSha: 'zz' }, { head: '../x' }]) expect(t(x).job, JSON.stringify(x)).toBe(false);
    expect(triagePr(pr(), { logins: [] }).job).toBe(false);
    expect(triagePr(null, { logins: ['owner'] }).job).toBe(false);
  });
  it('the approval stands on the EXACT head: nothing written into a commit can carry it over to a later one', () => {
    const forged = { commits: [{ oid: H, message: 'fix: x\n\nEbda-OS-Job: job_abc123', statuses: [] }, { oid: OLD, message: 'feat', statuses: [] }] };
    // a bare `APPROVE @<head>` comment approves nothing any more (P1-3): the gate retired it
    expect(t({ comments: [{ author: { login: 'owner' }, body: `APPROVE @${H}` }], statuses: [], ...forged })).toMatchObject({ job: false, why: expect.stringMatching(/nobody approved it at its head/) });
    expect(t({ statuses: [] }).job).toBe(false);
    expect(t({ statuses: [{ context: 'AI review', state: 'success', creator: { login: 'github-actions[bot]', type: 'Bot' } }] }).job).toBe(false); // the bot's verdict is not an approval
    expect(t({ statuses: [reviewStatus()] }).job).toBe(true);
  });
  it('what no edit can repair is never a job: cancelled checks, labels, verdicts, ratchets, checks still running', () => {
    expect(t(red('Unit', 'CANCELLED')).why).toMatch(/re-run, not a repair/);
    for (const n of ['Deploy workflow changes need the deploy-change label', 'AI review', 'Merge queue gate', 'PR body sections', 'Slop baselines', 'Expand-only migrations (Decision 8)']) expect(t(red(n)).why, n).toMatch(/only a person/);
    expect(t({ mergeable: 'MERGEABLE', checks: [{ name: 'Unit', conclusion: 'FAILURE' }, { name: 'Lint', status: 'IN_PROGRESS', conclusion: '' }] })).toMatchObject({ job: false, wait: true });
    expect(t({ mergeable: 'UNKNOWN' })).toMatchObject({ job: false, wait: true });
    expect(t({ mergeable: 'MERGEABLE' }).why).toBe('nothing to repair');
  });
  it('only the newest run of a check counts', () => {
    expect(checkState([{ name: 'u', conclusion: 'FAILURE', at: '2026-12-08T10:00:00Z' }, { name: 'u', conclusion: 'SUCCESS', at: '2026-12-08T11:00:00Z' }]).failed).toEqual([]);
    expect(checkState([{ name: 'u', conclusion: 'FAILURE', at: '2026-12-08T11:00:00Z' }, { name: 'u', conclusion: 'SUCCESS', at: '2026-12-08T10:00:00Z' }]).failed).toEqual(['u']);
  });
  it('money, sign-in, deletion, deploy config and production data wait for Ahmad, by path or by label; whole words only', () => {
    for (const [p, a] of [['apps/api/src/checkout/total.ts', 'money'], ['src/instapayConfirm.ts', 'money'], ['src/lib/auth.ts', 'auth'], ['src/deleteStore.ts', 'data-deletion'], ['apps/web/wrangler.jsonc', 'deploy-config'], ['.github/workflows/ci.yml', 'deploy-config'], ['db/migrations/01.sql', 'prod-data']]) expect(touchesOf([p]), p).toContain(a);
    expect(touchesOf(['src/author/environment.ts', 'src/urls.ts', 'docs/payments.md'])).toEqual([]);
    for (const l of ['risky', 'needs-ahmad', 'deploy-change', 'money-review-passed']) expect(t({ labels: [l] }), l).toMatchObject({ job: true, ask: true });
  });
  it('a file list that is not complete is not a targeted repair', () => {
    expect(t({ filesTotal: 101 }).job).toBe(false);
    expect(t({ filesTotal: undefined }).job).toBe(false);
  });
});

// ---------- one repair, real git ----------
const gitEnv = { ...process.env, GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@x', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@x' };
const g = (cwd, ...args) => execFileSync('git', args, { cwd, env: gitEnv, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
async function put(dir, files) {
  for (const [p, c] of Object.entries(files)) {
    if (c === null) await rm(join(dir, p));
    else {
      await mkdir(dirname(join(dir, p)), { recursive: true });
      await writeFile(join(dir, p), c);
    }
  }
  g(dir, 'add', '-A');
  g(dir, 'commit', '-q', '-m', 'change');
}

/** main and feat/x both change src/a.ts (a conflict) unless `feat` / `main` say otherwise. */
async function world({ feat = { 'src/a.ts': 'feat\n' }, main: onMain = { 'src/a.ts': 'main\n' } } = {}) {
  const root = await tmp();
  const seed = join(root, 'seed');
  await mkdir(seed, { recursive: true });
  g(seed, 'init', '-q', '-b', 'main');
  await put(seed, { 'src/a.ts': 'old\n', 'src/b.ts': 'b\n', 'src/a.test.ts': 'it("a")\n', 'package.json': '{}\n', '.github/workflows/ci.yml': 'on: pull_request\n' });
  g(seed, 'checkout', '-q', '-b', 'feat/x');
  await put(seed, feat);
  g(seed, 'checkout', '-q', 'main');
  await put(seed, onMain);
  await mkdir(join(root, 'o'), { recursive: true });
  const bare = join(root, 'o', 'r.git');
  g(root, 'clone', '-q', '--bare', seed, bare);
  return { root, seed, bare, head: g(bare, 'rev-parse', 'feat/x').trim() };
}

async function repair(w, { state = 'conflicting', claude, gh = {}, repo = {}, exposure = '[]', waste, files = ['src/a.ts'], cost = { input_tokens: 1000, output_tokens: 1000 } } = {}) {
  const calls = [];
  const fake = fakeGh({ pr: ghPr({ headRefOid: w.head, mergeable: state === 'conflicting' ? 'CONFLICTING' : 'MERGEABLE', files: files.map((path) => ({ path })), changedFiles: files.length }), ...gh });
  const exec = async (cmd, args, opts = {}) => {
    calls.push({ cmd, args, env: opts.env });
    if (cmd === 'git') return realExec(cmd, args, opts);
    if (cmd === 'gh') return fake.exec(cmd, args);
    if (cmd === 'python3') return { code: 0, stdout: typeof exposure === 'function' ? exposure(await readFile(join(args.at(-1), 'ci.yml'), 'utf8')) : exposure, stderr: '', timedOut: false };
    if (cmd === 'claude') {
      await claude?.(opts.cwd);
      opts.onLine?.(JSON.stringify({ type: 'result', is_error: false, result: 'Kept both sides.', usage: cost }));
    }
    return { code: 0, stdout: '', stderr: '', timedOut: false };
  };
  const dir = await tmp();
  const usage = new SpendLedgerGuard({ ledgerDir: join(dir, 'spend') });
  const guard = waste ?? new WasteGuard({ approvalLogins: ['owner'], dir: join(dir, 'waste') });
  const cfg = { workdir: join(w.root, 'work'), jobCapMin: 5, runCapMin: 30, jobBudgetUsd: 5, claudeModel: 'sonnet', claudeAuth: 'mac-api', maxTurns: 5, branchPrefix: 'os/fix-', claudeBin: 'claude', osHome: '/opt/os', gitName: 'hands', gitEmail: 'hands@x', gitleaks: '', gitHost: `file://${w.root}`, allowFileRemote: true, repos: { 'o/r': { defaultBranch: 'main', install: ['npm', 'ci'], test: ['npm', 'test'], prTest: ['npx', 'vitest', 'run', '--changed', 'origin/main'], ...repo } } };
  const job = { id: 'job_r1', lane: 'nightly', mergePolicy: 'pr-and-question', finding: { source: 'watcher', kind: 'pr-stuck', key: 'pr:o/r#7:x', title: 'PR', repo: 'o/r', url: 'https://github.com/o/r/pull/7', detail: { pr: 7, head: 'feat/x', state, headSha: w.head, approved: true } } };
  const brain = { leases: async () => ({ leases: [] }), outcome: async () => {}, usage: async () => {} };
  const [out] = await runBatch({ runId: 'r', kind: 'nightly', perJobCapMin: 5, jobs: [job] }, { brain, cfg, exec, usage, env: { PATH: process.env.PATH, HOME: w.root }, creds: { apiKey: 'sk-test-key' }, waste: guard });
  return { out, calls, guard, usage, paid: calls.some((c) => c.cmd === 'claude'), tip: g(w.bare, 'rev-parse', 'feat/x').trim() };
}
const resolve = (text = 'feat and main\n') => (W) => writeFile(join(W, 'src/a.ts'), text);

describe('a repair end to end (real git, stub Claude)', () => {
  it('a conflict: both sides merged, pushed to the PR branch as a fast-forward, main untouched, attempt and spend written down', async () => {
    const w = await world();
    const main0 = g(w.bare, 'rev-parse', 'main').trim();
    const { out, calls, guard, usage, tip } = await repair(w, { claude: resolve() });
    expect(out).toMatchObject({ status: 'pr_opened', claudeRan: true });
    expect(g(w.bare, 'show', 'feat/x:src/a.ts')).toBe('feat and main\n');
    expect(g(w.bare, 'rev-list', '--parents', '-1', tip).trim().split(' ').slice(1)).toEqual([w.head, main0]); // a merge commit on top of the approved head
    expect(g(w.bare, 'rev-parse', 'main').trim()).toBe(main0);
    const msg = g(w.bare, 'log', '-1', '--format=%B', tip);
    expect(msg).toMatch(/^fix: resolve the conflicts with main\n/);
    expect(msg.split('\n').every((l) => l.length <= 100)).toBe(true);
    expect(guard.load()['o/r#7']).toMatchObject([{ head: w.head, result: 'repair pushed' }]);
    expect(usage.spentUsd()).toBeGreaterThan(0);
    // the hands only read GitHub and push one branch: no label, comment, review, merge or PR call
    expect(calls.filter((c) => c.cmd === 'gh').every((c) => ['pr view', 'api graphql'].includes(c.args.slice(0, 2).join(' ')) || /\/statuses\?/.test(c.args[1]))).toBe(true);
  });
  it('the dependencies are installed before Claude, Claude gets an empty config dir, and only Claude sees the key', async () => {
    const { calls } = await repair(await world(), { claude: resolve() });
    const order = calls.filter((c) => ['npm', 'claude', 'npx'].includes(c.cmd));
    expect(order.map((c) => c.cmd)).toEqual(['npm', 'claude', 'npx']);
    expect(order[1].env).toMatchObject({ ANTHROPIC_API_KEY: 'sk-test-key', CLAUDE_CONFIG_DIR: expect.stringMatching(/job_r1\/claude-config$/) });
    expect(calls.filter((c) => c.cmd !== 'claude').some((c) => JSON.stringify(c).includes('sk-test-key'))).toBe(false);
    expect(order[1].args).toEqual(expect.arrayContaining(['--max-budget-usd', '5.00']));
  });
  it('main moves while Claude works: what landed in between is NOT undone by the repair', async () => {
    const w = await world();
    const { out } = await repair(w, {
      claude: async (W) => {
        await resolve()(W);
        await put(w.seed, { 'src/b.ts': 'landed meanwhile\n' });
        g(w.seed, 'push', '-q', w.bare, 'main');
      },
    });
    expect(out.status).toBe('pr_opened');
    // what main would be after merging the PR: the repair AND the commit that landed while Claude worked
    const merged = g(w.bare, 'merge-tree', '--write-tree', 'main', 'feat/x').trim();
    expect(g(w.bare, 'show', `${merged}:src/a.ts`)).toBe('feat and main\n');
    expect(g(w.bare, 'show', `${merged}:src/b.ts`)).toBe('landed meanwhile\n');
  });
  it('red checks: Claude gets the failing log, fenced as data, and the fix is pushed', async () => {
    const w = await world({ main: { 'src/c.ts': 'c\n' } });
    const { out, calls } = await repair(w, { state: 'failed-checks', claude: resolve('fixed\n') });
    expect(out.status).toBe('pr_opened');
    const prompt = calls.find((c) => c.cmd === 'claude').args[1];
    expect(prompt).toMatch(/<evidence-[0-9a-f]+>[\s\S]*AssertionError: expected 1 to be 2[\s\S]*<\/evidence-/);
    expect(prompt).toMatch(/Never turn a check green by weakening it/);
  });

  // everything below must cost nothing: Claude is never started
  const free = async (w, o, why) => {
    const r = await repair(w, o);
    expect(r.out.note).toMatch(why);
    expect(r.paid).toBe(false);
    expect(r.usage.spentUsd()).toBe(0);
    expect(r.tip).toBe(g(w.bare, 'rev-parse', 'feat/x').trim());
    return r;
  };
  it('$0: a repo whose workflows let PR code reach a secret is refused before Claude, and says so', async () => {
    await free(await world(), { exposure: '["ci.yml:guards:X"]' }, /^question: a PR-triggered workflow lets PR code reach repo secrets \(ci\.yml:guards:X\)/);
    await free(await world(), { exposure: 'not json' }, /could not check the repo workflows/);
  });
  it('$0: a red PR on an old branch does not get past the secrets check with its older workflows', async () => {
    const w = await world({ main: { '.github/workflows/ci.yml': 'on: pull_request # NEWER\n' } });
    await free(w, { state: 'failed-checks', exposure: (yml) => (yml.includes('NEWER') ? '["ci.yml:guards:X"]' : '[]') }, /lets PR code reach repo secrets \(ci\.yml:guards:X\)/);
  });
  it('$0: a conflict in a protected file or a manifest, a file one side deleted, a PR that merges cleanly', async () => {
    await free(await world({ feat: { 'package.json': '{"a":1}\n' }, main: { 'package.json': '{"a":2}\n' } }), {}, /conflict is in package\.json, which the hands never change/);
    await free(await world({ feat: { '.github/workflows/ci.yml': 'on: push\n' }, main: { '.github/workflows/ci.yml': 'on: pull_request # x\n' } }), {}, /conflict is in \.github/);
    await free(await world({ feat: { 'src/a.ts': null } }), {}, /one side deleted src\/a\.ts/);
    await free(await world({ main: { 'src/b.ts': 'x\n' } }), {}, /without a conflict now/);
  });
  it('$0: no readable log of the failing check, or a push after the approval was read', async () => {
    await free(await world({ main: { 'src/c.ts': 'c\n' } }), { state: 'failed-checks', gh: { log: null } }, /not started on a guess/);
    const w = await world();
    const approved = w.head;
    g(w.seed, 'checkout', '-q', 'feat/x');
    await put(w.seed, { 'src/z.ts': 'pushed later\n' });
    g(w.seed, 'push', '-q', w.bare, 'feat/x');
    await free({ ...w, head: approved }, {}, /not the approved commit/);
  });
  it('M04: a PR queued at the SAME approved head while Claude worked is not pushed to (the PR is read again right before the push)', async () => {
    const w = await world();
    let reads = 0;
    const queuedAfterFirst = () => reads++ > 0; // the gate's reading says "not queued", the last look before the push says "queued"
    const r = await repair(w, { claude: resolve(), gh: { inQueue: queuedAfterFirst } });
    expect(r.out.status).toBe('could_not_fix');
    expect(r.out.note).toMatch(/merge queue.*nothing pushed/);
    expect(r.paid).toBe(true); // the work was paid for, the push never happened
    expect(r.tip).toBe(w.head); // the PR branch is untouched
    expect(r.calls.some((c) => c.cmd === 'git' && c.args.includes('push'))).toBe(false);
  });
  it('$0: an attempt that cannot be written down is not paid for', async () => {
    const guard = new WasteGuard({ approvalLogins: ['owner'], dir: await tmp() });
    guard.write = () => { throw new Error('disk full'); };
    await repair(await world(), { waste: guard }).then((r) => {
      expect(r.out.note).toMatch(/disk full/);
      expect(r.paid).toBe(false);
    });
  });

  // paid, but nothing bad may leave the Mac
  const kept = async (w, o, why) => {
    const r = await repair(w, o);
    expect(r.out).toMatchObject({ status: 'could_not_fix', note: expect.stringMatching(why) });
    expect(r.tip).toBe(w.head);
  };
  it('not pushed: markers left, conflict untouched, a deleted or skipped test, a step into money the PR never touched', async () => {
    await kept(await world(), { claude: (W) => writeFile(join(W, 'src/b.ts'), 'x\n') }, /conflict in src\/a\.ts is not resolved/);
    await kept(await world(), { claude: async (W) => writeFile(join(W, 'src/a.ts'), `${await readFile(join(W, 'src/a.ts'), 'utf8')}more\n`) }, /conflict in src\/a\.ts is not resolved/);
    await kept(await world(), { claude: async (W) => { await resolve()(W); await rm(join(W, 'src/a.test.ts')); } }, /deletes or skips a test/);
    await kept(await world(), { claude: async (W) => { await resolve()(W); await writeFile(join(W, 'src/a.test.ts'), 'it.skip("a")\n'); } }, /deletes or skips a test/);
    await kept(await world(), { claude: async (W) => { await resolve()(W); await mkdir(join(W, 'src/payments')); await writeFile(join(W, 'src/payments/x.ts'), 'x\n'); } }, /would also touch money/);
  });
  it('another open PR that changes the same file stops a foreign file, not a file this PR already changes', async () => {
    const openPrs = [{ number: 9, headRefName: 'feat/y', files: [{ path: 'src/a.ts' }, { path: 'src/b.ts' }] }];
    expect((await repair(await world(), { gh: { openPrs }, claude: resolve() })).out.status).toBe('pr_opened');
    await kept(await world(), { gh: { openPrs }, claude: async (W) => { await resolve()(W); await writeFile(join(W, 'src/b.ts'), 'x\n'); } }, /open PR #9 already changes src\/b\.ts/);
  });
});

describe('the rehearsal and the status command', () => {
  it('readOnly lets only reads through', () => {
    const ro = readOnly(async () => 'ran');
    for (const a of [['pr', 'view', '7'], ['pr', 'list'], ['api', 'repos/o/r/commits/x/statuses', '--jq', '.'], ['api', 'repos/o/r/contents/.github/workflows']]) expect(() => ro('gh', a)).not.toThrow();
    for (const a of [['pr', 'merge', '7'], ['pr', 'edit', '7'], ['pr', 'comment', '7'], ['api', 'repos/o/r/commits/x/statuses', '-f', 'state=success'], ['api', 'repos/o/r/commits/x/comments', '-X', 'POST'], ['api', 'graphql', '--jq', '.'], ['run', 'rerun']]) expect(() => ro('gh', a), a.join(' ')).toThrow(/only reads/);
    for (const c of ['git', 'claude', 'npm']) expect(() => ro(c, ['push'])).toThrow(/only reads/);
  });
  it('--open-prs exists only as a dry run', async () => {
    const lines = [];
    expect(await main(['--open-prs', '--claim'], {}, (s) => lines.push(s))).toBe(64);
    expect(lines[0]).toMatch(/only exists as a rehearsal/);
  });
  it('--status reads local files only', async () => {
    const dir = await tmp();
    await writeFile(join(dir, '2026-12-01.usd'), '1.5000\n0.5000\n');
    await writeFile(join(dir, 'attempts.json'), JSON.stringify({ 'o/r#7': [{ head: H, sig: '', at: 1, usd: 2, result: 'repair pushed' }] }));
    const lines = [];
    expect(await main(['--status'], { HANDS_SPEND_LEDGER_DIR: dir, HANDS_WASTE_DIR: dir }, (s) => lines.push(s))).toBe(0);
    expect(lines).toEqual(['hands spend: $2.00 in total over 2 job(s), $0.00 today (UTC)', '  o/r#7: $2.00, 1 of 4 attempts, last: repair pushed']);
  });
  it('the fixture with the waste guards on walks an approved conflict to a push and refuses an unapproved PR', async () => {
    const lines = [];
    expect(await main(['--dry-run', '--fixture', join(import.meta.dirname, '..', 'fixtures', 'pr-repair.json')], { PATH: process.env.PATH, HOME: await tmp(), HANDS_WORKDIR: await tmp() }, (s) => lines.push(s))).toBe(0);
    const { outcomes } = JSON.parse(lines.at(-1));
    expect(outcomes.map((o) => o.status)).toEqual(['pr_opened', 'could_not_fix', 'could_not_fix']);
    expect(outcomes[1].note).toMatch(/nobody approved it/);
    expect(outcomes[2].note).toMatch(/touches money/);
  });
  it('the real config is valid and names the approval login', async () => {
    const c = JSON.parse(await readFile(join(import.meta.dirname, '..', '..', '..', 'config', 'hands.ebda.json'), 'utf8'));
    expect(validateConfig(c)).toBeNull();
    expect(c.approvalLogins.length).toBeGreaterThan(0);
    expect(validateConfig({ ...c, approvalLogins: 'x' })).toMatch(/approvalLogins/);
  });
  it('a stopped runner stops the children it started (Claude would go on spending)', async () => {
    const p = realExec(process.execPath, ['-e', 'setTimeout(() => {}, 60000)']);
    await new Promise((r) => setTimeout(r, 200));
    killStarted();
    expect((await p).code).not.toBe(0);
  });
});
