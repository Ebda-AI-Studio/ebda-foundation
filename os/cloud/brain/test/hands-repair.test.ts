// HANDS-REPAIR-1 on the brain: from `/fallback on --hands` to a claimed PR repair, with the deployed setting HANDS_HALT=1; and the Cloudflare stop that
// halted the hands every day because it counted the shops' traffic.
import { env, runInDurableObject, SELF } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';
import wrangler from '../wrangler.jsonc?raw';
import type { BrainDO } from '../src/brain-do';
import type { Env } from '../src/env';
import type { HandsBatch, HandsProvider } from '../src/hands';
import { estimateMonthlyUsd, OWN_WORKER, watchCfUsage } from '../src/watchers/cf-usage';
import { watchCostGuard } from '../src/watchers/cost-guard';
import { watchPrShepherd } from '../src/watchers/pr-shepherd';

const T0 = Date.UTC(2026, 11, 8, 12);
const MIN = 60_000;
const HOUR = 60 * MIN;
const H1 = 'a'.repeat(40);
const H2 = 'b'.repeat(40);
const CONFIG = JSON.stringify({ approvalLogins: ['owner'], repos: { 'o/r': {} } });

async function harness() {
  const stub = env.BRAIN.get(env.BRAIN.idFromName(crypto.randomUUID()));
  const sent: string[] = [];
  await runInDurableObject(stub, (b: BrainDO) => {
    b.hands = { name: 'stub', start: async () => ({ runId: 'x', provider: 'stub', startedAt: 0 }), stop: async () => ({ ok: true }), resume: async () => ({ ok: true }) } as unknown as HandsProvider;
    b.mappedRepos = new Set(['o/r']);
    const x = b as unknown as { env: Env };
    x.env = { ...x.env, HANDS_HALT: '1', HANDS_MAC_JOBS_PER_DAY: '5' } as Env;
    b.fetchImpl = (async (_u: RequestInfo | URL, init?: RequestInit) => {
      sent.push(JSON.parse(String(init?.body)).text);
      return new Response('{"ok":true}');
    }) as typeof fetch;
  });
  const run = <R>(fn: (b: BrainDO) => R | Promise<R>) => runInDurableObject(stub, (b: BrainDO) => fn(b));
  /** one reading of GitHub by the real watcher into the real Durable Object */
  const read = async (nodes: unknown[], now: number) => {
    const queries: string[] = [];
    const fetchImpl = (async (_u: RequestInfo | URL, init?: RequestInit) => {
      queries.push(JSON.parse(String(init?.body)).query);
      return Response.json({ data: { search: { pageInfo: { hasNextPage: false }, nodes } } });
    }) as typeof fetch;
    await watchPrShepherd({ env: { ...env, OS_ORGS: 'o', GITHUB_TOKEN: 't', HANDS_CONFIG_JSON: CONFIG } as Env, sink: stub as never, now, fetchImpl });
    return queries;
  };
  const claim = (now: number, max = 5) => run((b) => b.claim('mac-local', max, now, 'api')) as Promise<HandsBatch & { refused?: string }>;
  return { stub, sent, run, read, claim };
}

/** a `controller/review` status as GraphQL returns it: success, by a human approval login, naming a reviewer session (what the merge gate counts) */
const review = (o: Record<string, unknown> = {}) => ({ context: 'controller/review', state: 'SUCCESS', description: 'review ok session=reviewer-1', createdAt: '2026-12-08T10:00:00Z', creator: { login: 'owner', __typename: 'User' }, ...o });
const noReview = (sha: string) => ({ nodes: [{ commit: { oid: sha, status: null, statusCheckRollup: null } }] });

const node = (n: number, o: Record<string, unknown> = {}) => {
  const sha = (o.headRefOid as string) ?? H1;
  return {
    number: n, title: `t${n}`, url: `https://github.com/o/r/pull/${n}`, isDraft: false, updatedAt: new Date(T0 - n * MIN).toISOString(), mergeable: 'CONFLICTING', headRefName: `feat/${n}`, isCrossRepository: false, author: { login: 'owner', __typename: 'User' }, repository: { nameWithOwner: 'o/r' },
    commits: { nodes: [{ commit: { statusCheckRollup: { state: 'SUCCESS' } } }] }, headRefOid: sha, isInMergeQueue: false, labels: { nodes: [] }, files: { totalCount: 1, nodes: [{ path: 'src/a.ts' }] }, tip: { nodes: [{ commit: { oid: sha, status: { contexts: [review()] }, statusCheckRollup: null } }] },
    ...o,
  };
};

describe('from the switch to a claimed repair, HANDS_HALT=1 as deployed', () => {
  it('released: an approved PR becomes a job and the claim really returns it; not released: nothing changes from before', async () => {
    const h = await harness();
    await h.read([node(1)], T0);
    expect((await h.claim(T0 + MIN)).refused).toMatch(/HANDS_HALT is set/);
    await h.run((b) => b.releaseMacHands(360, T0 + 2 * MIN));
    expect((await h.claim(T0 + 3 * MIN)).refused).toMatch(/no approved PR/); // the old reading made a note, not a job
    await h.read([node(1)], T0 + 4 * MIN);
    const b = await h.claim(T0 + 5 * MIN);
    expect(b.refused).toBeUndefined();
    expect(b.jobs).toHaveLength(1);
    expect(b.jobs[0]!.finding).toMatchObject({ kind: 'pr-stuck', repo: 'o/r', detail: { pr: 1, head: 'feat/1', state: 'conflicting', headSha: H1, approved: true } });
    expect(await h.run((x) => x.runInfo(b.runId))).toEqual({ provider: 'mac-api' });
  });
  it('the plan being used up is exactly when this runs: 99 % weekly usage and the plan\'s 5 jobs a day do not stop it', async () => {
    const h = await harness();
    await h.run((b) => b.reportUsage({ weeklyUsedPct: 99, resetsAt: T0 + 48 * HOUR }, T0));
    await h.run((b) => b.releaseMacHands(720, T0));
    await h.read([1, 2, 3, 4, 5, 6, 7, 8].map((n) => node(n)), T0);
    const got: number[] = [];
    for (let i = 1; i <= 4; i++) got.push(...(await h.claim(T0 + i * MIN)).jobs.map((j) => Number(j.finding.detail!.pr)));
    expect(got).toEqual([1, 2, 3, 4, 5, 6, 7, 8]); // newest PR first, two per run
    expect((await h.run((b) => b.claim('mac-local', 5, T0 + 9 * MIN)) as { refused: string }).refused).toMatch(/weekly usage 99%/); // the login path keeps its guard
  });
  it('the API key gets approved PR repairs and nothing else from the queue; the login path still never gets a PR (ruling 4b-5)', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(360, T0));
    await h.run((b) => b.ingestFinding({ source: 'watcher', kind: 'docs', key: 'd', title: 'docs', repo: 'o/r' }, T0));
    await h.read([node(1, { author: { login: 'dependabot', __typename: 'Bot' } }), node(2, { tip: noReview(H1) }), node(3, { isCrossRepository: true }), node(4, { labels: { nodes: [{ name: 'hold' }] } }), node(5, { isInMergeQueue: true })], T0);
    expect((await h.claim(T0 + MIN)).refused).toMatch(/no approved PR/);
    await h.read([node(6)], T0 + 2 * MIN);
    expect(((await h.run((b) => b.claim('mac-local', 5, T0 + 3 * MIN))) as HandsBatch).jobs.map((j) => j.finding.kind)).toEqual(['docs']);
    expect((await h.claim(T0 + 4 * MIN)).jobs.map((j) => j.finding.detail!.pr)).toEqual([6]);
  });
  it('a status of another commit than the head approves nothing', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(360, T0));
    const status = { contexts: [review()] };
    await h.read([node(1, { tip: { nodes: [{ commit: { oid: H2, status } }] } })], T0);
    expect((await h.claim(T0 + MIN)).refused).toMatch(/no approved PR/);
    await h.read([node(1, { tip: { nodes: [{ commit: { oid: H1, status } }] } })], T0 + 2 * MIN);
    expect((await h.claim(T0 + 3 * MIN)).jobs).toHaveLength(1);
  });
  it('the nightly container run never takes an approved PR repair: it stays queued for the API-key Mac (P1-2)', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(360, T0));
    await h.read([node(1)], T0 + MIN);
    const started: string[][] = [];
    await h.run((b) => {
      (b as unknown as { env: Env }).env = { ...(b as unknown as { env: Env }).env, HANDS_HALT: '' } as Env; // the nightly container run is not the Mac: the deployed halt is for the Mac claim only here
      b.hands = { name: 'stub', start: async (batch: HandsBatch) => { started.push(batch.jobs.map((j) => j.finding.kind)); return { runId: batch.runId, provider: 'stub', startedAt: 0 }; }, stop: async () => ({ ok: true }), resume: async () => ({ ok: true }) } as unknown as HandsProvider;
    });
    expect(await h.run((b) => b.runNightly(T0 + 2 * MIN))).toMatchObject({ started: false, jobs: 0, reason: expect.stringMatching(/queue empty/) });
    expect(started).toEqual([]);
    await h.run((b) => b.ingestFinding({ source: 'watcher', kind: 'docs', key: 'd', title: 'docs', repo: 'o/r' }, T0 + 3 * MIN));
    expect(await h.run((b) => b.runNightly(T0 + 4 * MIN))).toMatchObject({ started: true, jobs: 1 });
    expect(started).toEqual([['docs']]); // the container run got the docs job and NOT the PR repair
    const b = await h.claim(T0 + 5 * MIN); // the PR repair is still queued, and the Mac on the API key gets it
    expect(b.jobs.map((j) => j.finding.kind)).toEqual(['pr-stuck']);
  });
  it('a leased repo stays untouched, a stored halt still wins', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(360, T0));
    await h.read([node(1)], T0);
    await h.run((b) => b.claimLease('o/r', 'controller', 60, undefined, T0));
    expect((await h.claim(T0 + MIN)).refused).toMatch(/no approved PR/);
    await h.run((b) => b.releaseLease('o/r', 'controller'));
    await h.run((b) => b.setHalt('money', T0 + MIN));
    expect((await h.claim(T0 + 2 * MIN)).refused).toMatch(/halted: money/);
  });
});

describe('money, sign-in, deletion, deploy config and production data: only Ahmad\'s own answer', () => {
  const money = () => node(1, { files: { totalCount: 1, nodes: [{ path: 'src/payments/charge.ts' }] } });
  it('silence is never a yes; proceed releases it; hold is final', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(720, T0));
    await h.read([money()], T0);
    await h.run((b) => b.tick(T0));
    expect(h.sent.filter((t) => /it touches money\. May the hands repair it\?/.test(t))).toHaveLength(1);
    await h.run((b) => b.releaseMacHands(720, T0 + 24 * HOUR));
    await h.run((b) => b.tick(T0 + 30 * HOUR)); // far past the 24 h deadline
    expect((await h.claim(T0 + 30 * HOUR)).refused).toMatch(/no approved PR/);
    const q = (await h.run((b) => b.state(T0 + 30 * HOUR))).questions[0]!;
    expect(q).toMatchObject({ default_opt: 'hold', reversible: 0 });
    await h.run((b) => b.answerQuestion(String(q.id), 'proceed', T0 + 30 * HOUR));
    expect((await h.claim(T0 + 30 * HOUR)).jobs[0]).toMatchObject({ answer: 'proceed' });

    const k = await harness();
    await k.run((b) => b.releaseMacHands(720, T0));
    await k.read([money()], T0);
    await k.run((b) => b.answerQuestion(String((b.state(T0) as { questions: Array<{ id: string }> }).questions[0]!.id), 'hold', T0 + MIN));
    await k.read([], T0 + 2 * MIN); // gone from one reading
    await k.read([money()], T0 + 3 * MIN); // and back
    expect((await k.run((b) => b.state(T0 + 3 * MIN))).questions).toHaveLength(0);
    expect((await k.claim(T0 + 4 * MIN)).refused).toMatch(/no approved PR/);
  });
});

describe('when a PR comes back', () => {
  const released = async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(720, T0));
    await h.read([node(1)], T0);
    return { h, job: (await h.claim(T0 + MIN)).jobs[0]! };
  };
  it('the same head is never handed out twice; a new approved head is, at once', async () => {
    const { h, job } = await released();
    await h.run((b) => b.recordOutcome(job.id, { status: 'could_not_fix', note: 'x' }, T0 + 10 * MIN));
    await h.read([node(1)], T0 + 48 * HOUR);
    await h.run((b) => b.releaseMacHands(720, T0 + 48 * HOUR));
    expect((await h.claim(T0 + 48 * HOUR)).refused).toMatch(/no approved PR/);
    await h.read([node(1, { headRefOid: H2 })], T0 + 49 * HOUR);
    expect((await h.claim(T0 + 49 * HOUR)).jobs).toHaveLength(1);
  });
  it('after a pushed repair the new head waits for a new approval, then it may be repaired again', async () => {
    const { h, job } = await released();
    await h.run((b) => b.recordOutcome(job.id, { status: 'pr_opened', note: 'question: pushed' }, T0 + 10 * MIN));
    await h.read([node(1, { headRefOid: H2, tip: { nodes: [{ commit: { oid: H2, status: null, statusCheckRollup: null } }] } })], T0 + 20 * MIN);
    expect((await h.claim(T0 + 21 * MIN)).refused).toMatch(/no approved PR/);
    await h.read([node(1, { headRefOid: H2 })], T0 + 30 * MIN);
    expect((await h.claim(T0 + 31 * MIN)).jobs[0]!.finding.detail).toMatchObject({ headSha: H2 });
  });
  it('switched off and on again: a job that was cancelled in between is there again; "GitHub is still working it out" cancels nothing', async () => {
    const h = await harness();
    await h.run((b) => b.releaseMacHands(60, T0));
    await h.read([node(1)], T0);
    await h.read([node(1, { mergeable: 'UNKNOWN' })], T0 + MIN);
    await h.run((b) => b.holdMacHands());
    await h.read([node(1)], T0 + 2 * HOUR); // off: the job is cancelled
    await h.run((b) => b.releaseMacHands(60, T0 + 3 * HOUR));
    await h.read([node(1)], T0 + 3 * HOUR);
    expect((await h.claim(T0 + 3 * HOUR + MIN)).jobs).toHaveLength(1);

    const u = await harness();
    await u.run((b) => b.releaseMacHands(60, T0));
    await u.read([node(1)], T0);
    await u.read([node(1, { mergeable: 'UNKNOWN' })], T0 + MIN);
    expect((await u.claim(T0 + 2 * MIN)).jobs).toHaveLength(1);
  });
});

describe('the reading itself', () => {
  it('the detailed query runs only while released', async () => {
    const h = await harness();
    expect((await h.read([], T0))[0]).not.toMatch(/isInMergeQueue/);
    await h.run((b) => b.releaseMacHands(60, T0));
    expect((await h.read([], T0))[0]).toMatch(/isInMergeQueue/);
  });
  it('POST /hands/claim {auth: api} needs the Mac token', async () => {
    const call = (t: string) => SELF.fetch('https://brain.test/hands/claim', { method: 'POST', headers: { Authorization: `Bearer ${t}` }, body: JSON.stringify({ max: 5, auth: 'api' }) });
    expect((await call('nope')).status).toBe(401);
    expect(await (await call('test-mac-token')).json()).toMatchObject({ refused: expect.any(String) });
  });
});

describe('the Cloudflare stop protects money, not the shops\' normal traffic', () => {
  /** why a claim of the released Mac would be refused: exactly what stopped it on 2026-12-02 */
  const macSees = (h: Awaited<ReturnType<typeof harness>>) => h.run((b) => (b.releaseMacHands(60, T0), b.macHalted(T0)));
  type V = Partial<Record<'do' | 'rows' | 'kv' | 'cont' | 'workers' | 'own', number | 'error'>>;
  const usage = async (v: V) => {
    const h = await harness();
    const all = { do: 212_062, rows: 100_000, kv: 400, cont: 0, workers: 150_000, own: 6_000, ...v };
    const fetchImpl = (async (_u: RequestInfo | URL, init?: RequestInit) => {
      const q = JSON.parse(String(init?.body)).query as string;
      const [ds, k] = (q.includes('scriptName') ? ['workersInvocationsAdaptive', 'own'] : [['durableObjectsInvocationsAdaptiveGroups', 'do'], ['durableObjectsPeriodicGroups', 'rows'], ['kvOperationsAdaptiveGroups', 'kv'], ['containersUsageAdaptiveGroups', 'cont'], ['workersInvocationsAdaptive', 'workers']].find(([d]) => q.includes(d!))!) as [string, keyof typeof all];
      if (all[k] === 'error') return Response.json({ data: null, errors: [{ message: 'unknown field' }] });
      return Response.json({ data: { viewer: { accounts: [{ [ds]: [{ sum: { [/sum\{(\w+)\}/.exec(q)![1]!]: all[k] } }] }] } } });
    }) as typeof fetch;
    await watchCfUsage({ env: { ...env, CF_API_TOKEN: 't', CF_ACCOUNT_ID: 'a'.repeat(32), CF_STOP_USD: '20', CF_WARN_USD: '10' } as Env, sink: h.stub as never, now: T0, fetchImpl });
    return macSees(h);
  };
  it('the real size of 2026-12-02 (212,062 Durable Object requests a day, about $0.80 a month) does not halt', async () => {
    expect(estimateMonthlyUsd({ doRequests: 212_062 })).toBeCloseTo(0.8, 1);
    expect(await usage({})).toBeNull();
  });
  it('a real runaway halts: Durable Object requests or rows that cost $20 a month, or the brain calling itself', async () => {
    expect(await usage({ do: 5_000_000 })).toMatch(/estimated spend \$2\d\.\d\d\/month/);
    expect(await usage({ rows: 3_000_000 })).toMatch(/estimated spend \$4\d\.\d\d\/month/);
    expect(await usage({ own: 100_000 })).toMatch(/requests to the OS brain itself: 100000/);
  });
  it('one unreadable dataset does not switch the money stop off', async () => {
    expect(await usage({ cont: 'error' })).toBeNull();
    expect(await usage({ cont: 'error', do: 5_000_000 })).toMatch(/estimated spend at least \$2\d/);
  });
  it('the own Worker name is the deployed one', () => expect(wrangler).toContain(`"name": "${OWN_WORKER}"`));

  const cost = async (requests: number, items: unknown[] = []) => {
    const h = await harness();
    const fetchImpl = (async (u: RequestInfo | URL) => (String(u).includes('billing') ? Response.json({ usageItems: items }) : Response.json({ data: { viewer: { accounts: [{ workersInvocationsAdaptive: [{ sum: { requests } }] }] } } }))) as typeof fetch;
    await watchCostGuard({ env: { ...env, CF_API_TOKEN: 't', CF_ACCOUNT_ID: 'a'.repeat(32), COST_GH_ORG: 'o', GITHUB_TOKEN: 't', CF_STOP_USD: '20' } as Env, sink: h.stub as never, now: T0, fetchImpl });
    return macSees(h);
  };
  it('cost-guard: using up the included Worker requests is no halt, $20 above them is; free Actions minutes are no spend', async () => {
    expect(await cost(12_000_000)).toBeNull();
    expect(await cost(80_000_000)).toMatch(/80000000 requests/);
    const min = { product: 'Actions', unitType: 'Minutes', quantity: 60_000 };
    expect(await cost(0, [{ ...min, netAmount: 0 }])).toBeNull();
    expect(await cost(0, [{ ...min, netAmount: 80 }])).toMatch(/60000 min/);
    expect(await cost(0, [min])).toMatch(/60000 min/);
  });
});
