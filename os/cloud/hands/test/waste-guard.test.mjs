// OS-FALLBACK-2: the waste guards of the API-key hands (no dollar cap). Each guard has a test that fails when the guard is removed.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { approvedAtHead } from '../lib/pr-triage.mjs';
import { decide, MAX_ATTEMPTS_PER_HEAD, MAX_ATTEMPTS_PER_PR, MAX_USD_PER_PR, statusLines, WasteGuard } from '../lib/waste-guard.mjs';
import { runBatch } from '../lib/run.mjs';
import { fakeGh, ghPr } from './gh-fields.mjs';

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
    expect((await g.gate('j1', 'o/r', 7, gh({ pr: ghPr({ comments: [] }) }), {})).reason).toMatch(/nobody approved it/);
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

describe('approvedAtHead (the canon gate approval, pinned to the head)', () => {
  const C = (login, body) => ({ author: { login }, body });
  const S = (context, state, login = 'owner') => ({ context, state, creator: { login } });
  it('an APPROVE @<head> comment from an approval login counts: full sha, 7-char prefix, own line in a longer comment', () => {
    expect(approvedAtHead(H1, [C('owner', `APPROVE @${H1}`)], [], ['owner'])).toBe(true);
    expect(approvedAtHead(H1, [C('owner', `APPROVE @${H1.slice(0, 7)}`)], [], ['Owner'])).toBe(true);
    expect(approvedAtHead(H1, [C('owner', `Opus main session\nAPPROVE @${H1}\nthanks`)], [], ['owner'])).toBe(true);
  });
  it('head-pinned: a comment for another head, a too-short prefix, or trailing text does not count', () => {
    expect(approvedAtHead(H2, [C('owner', `APPROVE @${H1}`)], [], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [C('owner', `APPROVE @${H1.slice(0, 6)}`)], [], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [C('owner', `APPROVE @${H1} but not really`)], [], ['owner'])).toBe(false);
  });
  it('only an approval login counts, and an empty login list approves nothing (fail closed)', () => {
    expect(approvedAtHead(H1, [C('stranger', `APPROVE @${H1}`)], [], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [C('owner', `APPROVE @${H1}`)], [], [])).toBe(false);
  });
  it('a success controller/review or controller/money-review status on the head counts; failure/pending, another context, a stranger do not', () => {
    expect(approvedAtHead(H1, [], [S('controller/review', 'success')], ['owner'])).toBe(true);
    expect(approvedAtHead(H1, [], [S('controller/money-review', 'success')], ['owner'])).toBe(true);
    expect(approvedAtHead(H1, [], [S('controller/review', 'failure')], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [], [S('ci/build', 'success')], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [], [S('controller/review', 'success', 'stranger')], ['owner'])).toBe(false);
  });
  it('only the NEWEST status of a context counts (newest first): a newer failure or pending beats an older success; a newer success beats an older failure', () => {
    expect(approvedAtHead(H1, [], [S('controller/review', 'failure'), S('controller/review', 'success')], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [], [S('controller/money-review', 'pending'), S('controller/money-review', 'success')], ['owner'])).toBe(false);
    expect(approvedAtHead(H1, [], [S('controller/review', 'success'), S('controller/review', 'failure')], ['owner'])).toBe(true);
    expect(approvedAtHead(H1, [], [S('controller/review', 'success', 'stranger'), S('controller/review', 'success')], ['owner'])).toBe(false); // the newest is a stranger's
  });
  it('WasteGuard.gate reads the head statuses: no comment but a success status approves; a lookup that fails is no approval', async () => {
    const dir = await tmp();
    const view = ghPr({ comments: [] });
    const stamp = [{ context: 'controller/review', state: 'success', creator: { login: 'owner' } }];
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j', 'o/r', 7, gh({ pr: view, statuses: stamp }), {})).ok).toBe(true);
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j2', 'o/r', 7, gh({ pr: view, statuses: 'error' }), {})).ok).toBe(false);
  });
});
