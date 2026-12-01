// OS-FALLBACK-2: the waste guards of the API-key hands (no dollar cap). Each guard has a test that fails when the guard is removed.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { decide, failingSignature, MAX_ATTEMPTS_PER_HEAD, WasteGuard } from '../lib/waste-guard.mjs';
import { runBatch } from '../lib/run.mjs';

const H1 = 'a'.repeat(40);
const H2 = 'b'.repeat(40);
const pr = (x = {}) => ({ number: 7, headRefOid: H1, isDraft: false, reviewDecision: 'APPROVED', labels: [], isInMergeQueue: false, statusCheckRollup: [{ name: 'unit', conclusion: 'FAILURE' }], ...x });
const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'waste-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });

describe('decide (pure)', () => {
  it('an approved, unqueued, non-draft PR with no history is allowed and carries its failing signature', () => {
    expect(decide(pr(), [])).toEqual({ ok: true, head: H1, sig: 'unit' });
  });
  it('never unreviewed work: not APPROVED (none, REVIEW_REQUIRED, CHANGES_REQUESTED) is refused', () => {
    for (const rd of ['', null, undefined, 'REVIEW_REQUIRED', 'CHANGES_REQUESTED']) expect(decide(pr({ reviewDecision: rd }), []).ok, String(rd)).toBe(false);
  });
  it('a required label that is missing is refused; present is allowed', () => {
    expect(decide(pr(), [], { requireLabels: ['safe-to-fix'] }).reason).toMatch(/lacks required label.*safe-to-fix/);
    expect(decide(pr({ labels: [{ name: 'safe-to-fix' }] }), [], { requireLabels: ['safe-to-fix'] }).ok).toBe(true);
  });
  it('a PR in the merge queue is requeued untouched; an unknown queue state counts as in the queue', () => {
    expect(decide(pr({ isInMergeQueue: true }), [])).toMatchObject({ ok: false, kind: 'requeue' });
    expect(decide(pr({ isInMergeQueue: undefined }), [])).toMatchObject({ ok: false, kind: 'requeue' });
  });
  it('a draft is refused', () => expect(decide(pr({ isDraft: true }), []).ok).toBe(false));
  it('max 2 attempts per head: the third is refused, a NEW head starts again', () => {
    const h = (head, sig = '') => ({ head, sig, at: 1 });
    expect(MAX_ATTEMPTS_PER_HEAD).toBe(2);
    expect(decide(pr({ statusCheckRollup: [] }), [h(H1), h(H1)]).reason).toMatch(/already had 2 attempts/);
    expect(decide(pr({ statusCheckRollup: [] }), [h(H1)]).ok).toBe(true);
    expect(decide(pr({ headRefOid: H2, statusCheckRollup: [] }), [h(H1), h(H1)]).ok).toBe(true);
  });
  it('no progress: the same failing check as after the last attempt stops the PR, a different one does not', () => {
    expect(decide(pr({ headRefOid: H2 }), [{ head: H1, sig: 'unit', at: 1 }]).reason).toMatch(/no progress/);
    expect(decide(pr({ headRefOid: H2, statusCheckRollup: [{ name: 'lint', conclusion: 'FAILURE' }] }), [{ head: H1, sig: 'unit', at: 1 }]).ok).toBe(true);
  });
  it('unreadable PR data refuses (fail closed)', () => {
    for (const bad of [null, {}, pr({ number: 'x' }), pr({ headRefOid: 'zz' })]) expect(decide(bad, []).ok).toBe(false);
  });
  it('failingSignature lists only failing checks, sorted and de-duplicated', () => {
    expect(failingSignature([{ name: 'b', conclusion: 'FAILURE' }, { name: 'a', state: 'ERROR' }, { name: 'c', conclusion: 'SUCCESS' }, { name: 'a', conclusion: 'TIMED_OUT' }])).toBe('a|b');
    expect(failingSignature(undefined)).toBe('');
  });
});

describe('WasteGuard (gh lookup + attempt ledger)', () => {
  const ghOk = (p) => async () => ({ code: 0, stdout: JSON.stringify(p), stderr: '' });
  it('counts attempts per head across instances and refuses the third', async () => {
    const dir = await tmp();
    const statuses = [];
    for (let i = 0; i < 3; i++) {
      const g = new WasteGuard({ dir });
      const d = await g.gate(`j${i}`, 'o/r', 'os/fix-x', ghOk(pr({ statusCheckRollup: [] })), {});
      statuses.push(d.ok);
      g.record(`j${i}`);
    }
    expect(statuses).toEqual([true, true, false]);
  });
  it('a gate that is not recorded (job refused) costs no attempt', async () => {
    const dir = await tmp();
    const g = new WasteGuard({ dir });
    await g.gate('j1', 'o/r', 'b', ghOk(pr({ reviewDecision: 'REVIEW_REQUIRED' })), {});
    g.record('j1');
    expect((await new WasteGuard({ dir }).gate('j2', 'o/r', 'b', ghOk(pr({ statusCheckRollup: [] })), {})).ok).toBe(true);
  });
  it('a failed or non-JSON gh lookup refuses; an unreadable ledger refuses', async () => {
    const dir = await tmp();
    expect((await new WasteGuard({ dir }).gate('j', 'o/r', 'b', async () => ({ code: 1, stdout: JSON.stringify(pr()), stderr: 'no' }), {})).ok).toBe(false); // a non-zero exit refuses even with parseable output
    expect((await new WasteGuard({ dir }).gate('j', 'o/r', 'b', async () => ({ code: 0, stdout: 'nope', stderr: '' }), {})).ok).toBe(false);
    const g = new WasteGuard({ dir });
    g.file = () => dir; // a directory where the file should be: EISDIR
    expect((await g.gate('j', 'o/r', 'b', ghOk(pr()), {})).reason).toMatch(/ledger unreadable/);
  });
  it('asks gh for the merge-queue and review fields, read-only', async () => {
    let args;
    await new WasteGuard({ dir: await tmp() }).gate('j', 'o/r', 'br', async (c, a) => { args = [c, ...a]; return { code: 0, stdout: JSON.stringify(pr()), stderr: '' }; }, {});
    expect(args.slice(0, 5)).toEqual(['gh', 'pr', 'view', 'br', '--repo']);
    expect(args.at(-1)).toMatch(/isInMergeQueue.*reviewDecision|reviewDecision.*isInMergeQueue/);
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
