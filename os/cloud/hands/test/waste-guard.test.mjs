// OS-FALLBACK-2: the waste guards of the API-key hands (no dollar cap). Each guard has a test that fails when the guard is removed.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { reviewedAtHead } from '../lib/pr-triage.mjs';
import { decide, MAX_ATTEMPTS_PER_HEAD, MAX_ATTEMPTS_PER_PR, MAX_USD_PER_PR, statusLines, WasteGuard } from '../lib/waste-guard.mjs';
import { runBatch } from '../lib/run.mjs';
import { fakeGh, ghPr, reviewStatus } from './gh-fields.mjs';

const H1 = 'a'.repeat(40);
const H2 = 'b'.repeat(40);
const pr = (x = {}) => ({ number: 7, headSha: H1, labels: [], ...x });
const gh = (o) => fakeGh(o).exec;
const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'waste-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });

describe('decide (pure): attempts, progress, spend', () => {
  const h = (head, sig = '', usd = 0) => ({ head, sig, at: 1, usd });
  it('no history: allowed, and it carries the failing checks it starts from', () => {
    expect(decide(pr(), 'unit', undefined)).toEqual({ ok: true, head: H1, sig: 'unit' });
  });
  it('a required label that is missing is refused; present is allowed', () => {
    expect(decide(pr(), '', [], { requireLabels: ['safe-to-fix'] }).reason).toMatch(/lacks required label.*safe-to-fix/);
    expect(decide(pr({ labels: ['safe-to-fix'] }), '', [], { requireLabels: ['safe-to-fix'] }).ok).toBe(true);
  });
  it('max 2 attempts per head: the third is refused, a NEW head starts again', () => {
    expect(MAX_ATTEMPTS_PER_HEAD).toBe(2);
    expect(decide(pr(), '', [h(H1), h(H1)]).reason).toMatch(/already had 2 attempts/);
    expect(decide(pr(), '', [h(H1)]).ok).toBe(true);
    expect(decide(pr({ headSha: H2 }), '', [h(H1), h(H1)]).ok).toBe(true);
  });
  it('max 4 attempts per PR however many heads, and $10 per PR', () => {
    const four = ['1', '2', '3', '4'].map((c, i) => h(c.repeat(40), `check${i}`, 0.5));
    expect(four).toHaveLength(MAX_ATTEMPTS_PER_PR);
    expect(decide(pr(), 'new', four).reason).toMatch(/4 attempts over all heads/);
    expect(decide(pr(), 'new', four.slice(1)).ok).toBe(true);
    expect(MAX_USD_PER_PR).toBe(10);
    expect(decide(pr(), 'new', [h(H2, 'a', 5), h(H2, 'b', 5)]).reason).toMatch(/already cost \$10\.00/);
  });
  it('no progress: the same failing check as the last attempt started from stops the PR, a different one does not', () => {
    expect(decide(pr({ headSha: H2 }), 'unit', [h(H1, 'unit')]).reason).toMatch(/no progress/);
    expect(decide(pr({ headSha: H2 }), 'lint', [h(H1, 'unit')]).ok).toBe(true);
  });
});

describe('WasteGuard (gh lookup + attempt ledger)', () => {
  const guard = (dir) => new WasteGuard({ approvalLogins: ['owner'], dir });
  const conflict = ghPr({ mergeable: 'CONFLICTING' });
  it('counts attempts per head across instances and refuses the third', async () => {
    const dir = await tmp();
    const seen = [];
    for (let i = 0; i < 3; i++) {
      const g = guard(dir);
      seen.push((await g.gate(`j${i}`, 'o/r', 7, gh({ pr: conflict }), {})).ok);
      g.record(`j${i}`);
    }
    expect(seen).toEqual([true, true, false]);
  });
  it('a refused PR costs no attempt', async () => {
    const dir = await tmp();
    const g = guard(dir);
    expect((await g.gate('j1', 'o/r', 7, gh({ pr: ghPr(), statuses: [] }), {})).reason).toMatch(/nobody approved it/);
    g.record('j1', { usd: 1 });
    expect(g.load()).toEqual({});
  });
  it('an attempt is on disk, at the full job budget, BEFORE Claude starts: a Mac that dies mid-job has used it up', async () => {
    const dir = await tmp();
    const g = guard(dir);
    await g.gate('j1', 'o/r', 7, gh(), {});
    g.begin('j1', 5);
    expect(guard(dir).load()['o/r#7']).toMatchObject([{ head: H1, sig: 'unit', usd: 5, result: 'started, not finished' }]); // read by a fresh instance
    g.record('j1', { usd: 0.42, result: 'repair pushed' });
    expect(guard(dir).load()['o/r#7']).toMatchObject([{ usd: 0.42, result: 'repair pushed' }]); // one attempt, corrected, not two
  });
  it('a failed or non-JSON gh lookup refuses; an unreadable ledger refuses; an unknown queue state waits', async () => {
    const dir = await tmp();
    expect((await guard(dir).gate('j', 'o/r', 7, gh({ pr: null }), {})).reason).toMatch(/cannot read the PR/);
    expect((await guard(dir).gate('j', 'o/r', 7, gh({ pr: 'nope' }), {})).reason).toMatch(/not JSON/);
    expect(await guard(dir).gate('j', 'o/r', 7, gh({ inQueue: 'error' }), {})).toMatchObject({ ok: false, kind: 'requeue' });
    const g = guard(dir);
    g.file = () => dir; // a directory where the file should be: EISDIR
    expect((await g.gate('j', 'o/r', 7, gh(), {})).reason).toMatch(/ledger unreadable/);
  });
  it('only asks gh for fields gh has: the fake refuses an unknown one, as the real gh did with isInMergeQueue', async () => {
    const { exec, calls } = fakeGh();
    expect((await guard(await tmp()).gate('j', 'o/r', 7, exec, {})).ok).toBe(true);
    expect((await exec('gh', ['pr', 'view', '7', '--json', 'number,isInMergeQueue'])).stderr).toMatch(/Unknown JSON field/);
    expect(calls[0].slice(0, 5)).toEqual(['gh', 'pr', 'view', '7', '--repo']);
  });
});

describe('--status lines', () => {
  it('the total, today, and every PR with its attempts and last result; an unreadable ledger is said, not shown as $0', () => {
    const l = statusLines({ 'o/r#7': [{ at: 1, usd: 1.5, result: 'timed_out: cap' }, { at: 5, usd: 0.5, result: 'repair pushed' }], 'o/r#8': [{ at: 9, usd: 2 }] }, [['2026-12-07', 1.5, 1], ['2026-12-08', 2.5, 2]], '2026-12-08');
    expect(l).toEqual(['hands spend: $4.00 in total over 3 job(s), $2.50 today (UTC)', '  o/r#8: $2.00, 1 of 4 attempts, last: unknown', '  o/r#7: $2.00, 2 of 4 attempts, last: repair pushed']);
    expect(statusLines(null, [])[0]).toMatch(/unreadable/);
  });
});

describe('one job at a time and a runaway job is not the day', () => {
  it('runBatch never overlaps two jobs, and one failing job does not stop the next', async () => {
    let live = 0, max = 0;
    const brain = { outcome: async () => {}, usage: async () => {}, leases: async () => { live++; max = Math.max(max, live); await new Promise((r) => setTimeout(r, 15)); live--; return { leases: [{ repo: 'o/r', holder: 'c', expiresAt: Date.now() + 1e6 }] }; } };
    const usage = { thresholdPct: 100, cli: null, check: async () => ({ allowed: true, reason: 'ok' }), observe() {}, record() {} };
    const jobs = ['j1', 'j2', 'j3'].map((id) => ({ id, finding: { kind: 'docs', repo: 'o/r' } }));
    const res = await runBatch({ runId: 'r', kind: 'nightly', perJobCapMin: 5, jobs }, { brain, cfg: { repos: { 'o/r': {} }, jobCapMin: 5, runCapMin: 30 }, exec: async () => ({ code: 1, stdout: '', stderr: '', timedOut: false }), usage, env: {}, creds: {} });
    expect(max).toBe(1);
    expect(res).toHaveLength(3);
  });
});

describe('reviewedAtHead (the merge gate\'s own review check: session= + a human approval login; no bare comment)', () => {
  const S = (x = {}) => reviewStatus(x);
  it('a success controller/review by a human approval login with a session= description approves', () => {
    expect(reviewedAtHead([S()], ['owner'])).toBe(true);
    expect(reviewedAtHead([S()], ['Owner'])).toBe(true);
  });
  it('no session=<id> in the description: nosession, no approval (reviewer != author cannot be checked)', () => {
    expect(reviewedAtHead([S({ description: 'looks good' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ description: 'session=' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ description: null })], ['owner'])).toBe(false);
  });
  it('only a human: a Bot creator, or an unknown creator type, never approves, even under an approval login', () => {
    expect(reviewedAtHead([S({ creator: { login: 'owner', type: 'Bot' } })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ creator: { login: 'owner' } })], ['owner'])).toBe(false);
  });
  it('only an approval login counts; an empty login list approves nothing (fail closed); a stranger neither approves nor rejects', () => {
    expect(reviewedAtHead([S({ creator: { login: 'stranger', type: 'User' } })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S()], [])).toBe(false);
    expect(reviewedAtHead([S(), S({ createdAt: '2026-12-08T11:00:00Z', state: 'failure', creator: { login: 'stranger', type: 'User' } })], ['owner'])).toBe(true);
  });
  it('only controller/review counts: money-review, another context, a failure or a pending status do not', () => {
    expect(reviewedAtHead([S({ context: 'controller/money-review' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ context: 'ci/build' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ state: 'failure' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ state: 'pending' })], ['owner'])).toBe(false);
  });
  it('the NEWEST row by an approval login decides, whatever the list order; at the same second a non-success wins; a missing timestamp is unreadable', () => {
    const old = S({ createdAt: '2026-12-08T09:00:00Z' });
    const bad = S({ createdAt: '2026-12-08T11:00:00Z', state: 'failure' });
    expect(reviewedAtHead([old, bad], ['owner'])).toBe(false);
    expect(reviewedAtHead([bad, old], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ createdAt: '2026-12-08T12:00:00Z' }), bad], ['owner'])).toBe(true);
    expect(reviewedAtHead([S(), S({ state: 'failure' })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ createdAt: undefined })], ['owner'])).toBe(false);
    expect(reviewedAtHead([S({ createdAt: 'not a date' })], ['owner'])).toBe(false);
  });
  it('a comment never approves: a PR with an APPROVE @<head> comment and no review status is refused by the gate', async () => {
    const view = ghPr({ comments: [{ author: { login: 'owner' }, body: `APPROVE @${H1}` }] });
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir: await tmp() }).gate('j', 'o/r', 7, gh({ pr: view, statuses: [] }), {})).reason).toMatch(/nobody approved it/);
  });
  it('WasteGuard.gate reads the head statuses: a good review status approves; a lookup that fails is no approval', async () => {
    const dir = await tmp();
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j', 'o/r', 7, gh({ pr: ghPr(), statuses: [S()] }), {})).ok).toBe(true);
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j2', 'o/r', 7, gh({ pr: ghPr(), statuses: 'error' }), {})).ok).toBe(false);
  });
});

describe('WasteGuard.recheck (the last look before a push, M04)', () => {
  const guard = async () => new WasteGuard({ approvalLogins: ['owner'], dir: await tmp() });
  it('ok only when the PR is readable, NOT queued and still at the approved head', async () => {
    expect(await (await guard()).recheck('o/r', 7, gh({ pr: ghPr({ headRefOid: H1 }) }), {}, H1)).toEqual({ ok: true });
  });
  it('queued at the same head: refused (the head did not move, so a fast-forward push would still succeed and eject it)', async () => {
    expect(await (await guard()).recheck('o/r', 7, gh({ pr: ghPr({ headRefOid: H1 }), inQueue: true }), {}, H1)).toMatchObject({ ok: false, reason: expect.stringMatching(/merge queue/) });
  });
  it('an unknown queue answer counts as queued; a moved head or an unreadable PR is refused', async () => {
    const g = await guard();
    expect((await g.recheck('o/r', 7, gh({ pr: ghPr({ headRefOid: H1 }), inQueue: 'error' }), {}, H1)).ok).toBe(false);
    expect(await g.recheck('o/r', 7, gh({ pr: ghPr({ headRefOid: H2 }) }), {}, H1)).toMatchObject({ ok: false, reason: expect.stringMatching(/head moved/) });
    expect((await g.recheck('o/r', 7, gh({ pr: null }), {}, H1)).ok).toBe(false);
  });
});
