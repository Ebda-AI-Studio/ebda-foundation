// OS-FALLBACK-2: the waste guards of the API-key hands (no dollar cap). Each guard has a test that fails when the guard is removed.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { approvedAtHead, decide, failingSignature, MAX_ATTEMPTS_PER_HEAD, WasteGuard } from '../lib/waste-guard.mjs';
import { runBatch } from '../lib/run.mjs';

const H1 = 'a'.repeat(40);
const H2 = 'b'.repeat(40);
const pr = (x = {}) => ({ number: 7, headRefOid: H1, isDraft: false, canonApproved: true, comments: [{ author: { login: 'owner' }, body: 'APPROVE @' + H1 }], labels: [], isInMergeQueue: false, statusCheckRollup: [{ name: 'unit', conclusion: 'FAILURE' }], ...x });
const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'waste-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });

describe('decide (pure)', () => {
  it('an approved, unqueued, non-draft PR with no history is allowed and carries its failing signature', () => {
    expect(decide(pr(), [])).toEqual({ ok: true, head: H1, sig: 'unit' });
  });
  it('never unreviewed work: a PR without the canon approval at its head is refused, whatever GitHub says', () => {
    for (const ok of [false, undefined, null, 'yes']) expect(decide(pr({ canonApproved: ok }), []).ok, String(ok)).toBe(false);
    expect(decide(pr({ canonApproved: false, reviewDecision: 'APPROVED' }), []).ok).toBe(false); // reviewDecision is not the predicate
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
      const g = new WasteGuard({ approvalLogins: ['owner'], dir });
      const d = await g.gate(`j${i}`, 'o/r', 'os/fix-x', ghOk(pr({ statusCheckRollup: [] })), {});
      statuses.push(d.ok);
      g.record(`j${i}`);
    }
    expect(statuses).toEqual([true, true, false]);
  });
  it('a gate that is not recorded (job refused) costs no attempt', async () => {
    const dir = await tmp();
    const g = new WasteGuard({ approvalLogins: ['owner'], dir });
    await g.gate('j1', 'o/r', 'b', ghOk(pr({ comments: [] })), {});
    g.record('j1');
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j2', 'o/r', 'b', ghOk(pr({ statusCheckRollup: [] })), {})).ok).toBe(true);
  });
  it('a failed or non-JSON gh lookup refuses; an unreadable ledger refuses', async () => {
    const dir = await tmp();
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j', 'o/r', 'b', async () => ({ code: 1, stdout: JSON.stringify(pr()), stderr: 'no' }), {})).ok).toBe(false); // a non-zero exit refuses even with parseable output
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j', 'o/r', 'b', async () => ({ code: 0, stdout: 'nope', stderr: '' }), {})).ok).toBe(false);
    const g = new WasteGuard({ approvalLogins: ['owner'], dir });
    g.file = () => dir; // a directory where the file should be: EISDIR
    expect((await g.gate('j', 'o/r', 'b', ghOk(pr()), {})).reason).toMatch(/ledger unreadable/);
  });
  it('asks gh for the merge-queue and review fields, read-only', async () => {
    let args;
    await new WasteGuard({ approvalLogins: ['owner'], dir: await tmp() }).gate('j', 'o/r', 'br', async (c, a) => { args ??= [c, ...a]; return { code: 0, stdout: JSON.stringify(pr()), stderr: '' }; }, {});
    expect(args.slice(0, 5)).toEqual(['gh', 'pr', 'view', 'br', '--repo']);
    expect(args.at(-1)).toMatch(/isInMergeQueue.*comments|comments.*isInMergeQueue/);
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
    const view = pr({ comments: [] });
    const exec = (statusCode, statuses) => async (cmd, args) => (args[0] === 'api' ? { code: statusCode, stdout: JSON.stringify(statuses), stderr: '' } : { code: 0, stdout: JSON.stringify(view), stderr: '' });
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j', 'o/r', 'b', exec(0, [{ context: 'controller/review', state: 'success', creator: { login: 'owner' } }]), {})).ok).toBe(true);
    expect((await new WasteGuard({ approvalLogins: ['owner'], dir }).gate('j2', 'o/r', 'b', exec(1, []), {})).ok).toBe(false);
  });
});
