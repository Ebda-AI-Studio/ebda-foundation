// OS-FALLBACK-2: the waste gate inside runJob (pr-stuck jobs only, only when ctx.waste is set = Mac API-key mode).
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { runJob } from '../lib/job.mjs';
import { WasteGuard } from '../lib/waste-guard.mjs';
import { fakeGh, ghPr } from './gh-fields.mjs';

const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'wj-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });
const stuck = (x = {}, state = 'failed-checks') => ({ id: 'job_ws1', mergePolicy: 'pr-and-question', finding: { source: 'w', kind: 'pr-stuck', key: 'k', title: 't', repo: 'o/r', detail: { pr: 7, head: 'feat/x', state } }, ...x });
const NO_LEASES = { leases: async () => ({ leases: [] }) };
const guard = async () => new WasteGuard({ approvalLogins: ['owner'], dir: await tmp() });

async function run(gh, { waste, job = stuck(), repo = {} } = {}) {
  const calls = [];
  const g = fakeGh(gh);
  const exec = async (cmd, args) => {
    calls.push([cmd, ...args]);
    if (cmd === 'gh') return g.exec(cmd, args);
    if (cmd === 'git' && args.includes('clone')) return { code: 1, stdout: '', stderr: 'clone stub', timedOut: false }; // proves the gate let the job reach the clone
    return { code: 0, stdout: '', stderr: '', timedOut: false };
  };
  const cfg = { workdir: await tmp(), jobCapMin: 5, runCapMin: 30, claudeModel: 'sonnet', maxTurns: 3, branchPrefix: 'os/fix-', claudeBin: 'claude', osHome: '/opt/os', gitName: 'n', gitEmail: 'e@x', gitleaks: '', repos: { 'o/r': { defaultBranch: 'main', install: ['npm', 'ci'], test: ['npm', 'test'], mergeGate: ['true'], ...repo } } };
  const out = await runJob(job, { brain: NO_LEASES, cfg, exec, env: { PATH: '/bin', HOME: '/h' }, creds: { ghToken: 'g' }, waste });
  return { out, calls, cloned: calls.some((c) => c[0] === 'git' && c.includes('clone')) };
}

describe('runJob with the waste guard', () => {
  it('an approved PR passes the gate and the job proceeds (to the clone)', async () => {
    const { out, cloned } = await run({}, { waste: await guard() });
    expect(cloned).toBe(true);
    expect(out.note).toMatch(/clone failed/);
  });
  it('an unapproved PR: could_not_fix, nothing cloned, nothing asked of the model', async () => {
    const { out, cloned, calls } = await run({ pr: ghPr({ comments: [] }) }, { waste: await guard() });
    expect(out.status).toBe('could_not_fix');
    expect(out.note).toMatch(/waste-guard: .*nobody approved it at its head/);
    expect(cloned).toBe(false);
    expect(calls.some((c) => c[0] === 'claude')).toBe(false);
    expect(out.note).not.toMatch(/^question:/); // never a Telegram question for a guard refusal
  });
  it('a PR in the merge queue goes back to the queue untouched (skipped_usage)', async () => {
    const { out, cloned } = await run({ inQueue: true }, { waste: await guard() });
    expect(out.status).toBe('skipped_usage');
    expect(cloned).toBe(false);
  });
  it('the live file list decides about money: a job made before the PR touched it is stopped, and Ahmad\'s proceed lets it through', async () => {
    const gh = { pr: ghPr({ files: [{ path: 'src/payments/charge.ts' }] }) };
    const no = await run(gh, { waste: await guard() });
    expect(no.out).toMatchObject({ status: 'could_not_fix', note: expect.stringMatching(/^question: .*touches money.*Ahmad's own answer/) });
    expect(no.cloned).toBe(false);
    expect((await run(gh, { waste: await guard(), job: stuck({ answer: 'proceed' }) })).cloned).toBe(true);
  });
  it('a PR whose trouble changed since the job was made is left for the next reading', async () => {
    const { out, cloned } = await run({ pr: ghPr({ mergeable: 'CONFLICTING' }) }, { waste: await guard() });
    expect(out.note).toMatch(/changed since the job was made \(now conflicting\)/);
    expect(cloned).toBe(false);
  });
  it('the repo requireLabels config is honoured', async () => {
    const w = await guard();
    expect((await run({}, { waste: w, repo: { requireLabels: ['fix-ok'] } })).out.note).toMatch(/lacks required label/);
    expect((await run({ pr: ghPr({ labels: [{ name: 'fix-ok' }] }) }, { waste: w, repo: { requireLabels: ['fix-ok'] } })).cloned).toBe(true);
  });
  it('an unreadable PR lookup refuses (fail closed)', async () => {
    const { out, cloned } = await run({ pr: null }, { waste: await guard() });
    expect(out.status).toBe('could_not_fix');
    expect(cloned).toBe(false);
  });
  it('every run that passed the gate counts as an attempt: the third on the same head is refused', async () => {
    const dir = await tmp();
    const seen = [];
    for (let i = 0; i < 3; i++) seen.push((await run({ pr: ghPr({ mergeable: 'CONFLICTING' }) }, { job: stuck({}, 'conflicting'), waste: new WasteGuard({ approvalLogins: ['owner'], dir }) })).cloned);
    expect(seen).toEqual([true, true, false]);
  });
  it('no waste guard (login mode, container): the gate is not consulted and no gh pr view is made', async () => {
    const { calls, cloned } = await run({ pr: ghPr({ comments: [] }) }, {});
    expect(cloned).toBe(true);
    expect(calls.some((c) => c[0] === 'gh' && c[2] === 'view')).toBe(false);
  });
});
