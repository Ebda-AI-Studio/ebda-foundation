// COST-BOUNDED-1216 / BILL-CAP-1221: the daily Cloudflare cost meter. fetch and the finding sink are injected; nothing leaves the test.
import { env } from 'cloudflare:workers';
import { SELF } from 'cloudflare:test';
import { beforeEach, describe, expect, it } from 'vitest';
import { classifyFinding, HALT_KINDS } from '../src/classify';
import type { Env } from '../src/env';
import type { Finding } from '../src/findings';
import type { Sink, WatchCtx } from '../src/watchers/common';
import { billingPeriod, recordStoreCount, watchCostMeter } from '../src/watchers/cost-meter';

const NOW = Date.UTC(2026, 11, 22, 12);
const M = 1_000_000;

/** One row per dataset: a quiet month, well inside every included amount. */
const quiet = (): Record<string, unknown[]> => ({
  workersInvocationsAdaptive: [{ sum: { requests: 1000 }, quantiles: { cpuTimeP50: 2000 }, dimensions: { scriptName: 'ebda-api' } }],
  durableObjectsInvocationsAdaptiveGroups: [{ sum: { requests: 1000 } }],
  d1AnalyticsAdaptiveGroups: [{ sum: { rowsRead: 1000, rowsWritten: 10 }, dimensions: { databaseId: 'db1' } }],
  d1StorageAdaptiveGroups: [{ max: { databaseSizeBytes: 1e9 }, dimensions: { databaseId: 'db1' } }],
  kvOperationsAdaptiveGroups: [{ sum: { requests: 100 }, dimensions: { actionType: 'read' } }],
  r2OperationsAdaptiveGroups: [{ sum: { requests: 100 }, dimensions: { actionType: 'GetObject' } }],
  r2StorageAdaptiveGroups: [{ max: { payloadSize: 1e9, metadataSize: 0 }, dimensions: { bucketName: 'media' } }],
  queueMessageOperationsAdaptiveGroups: [{ sum: { billableOperations: 100 } }],
  containersUsageAdaptiveGroups: [{ sum: { cpuTimeSec: 1, allocatedMemory: 1, allocatedDisk: 1 } }],
});

/** Each dataset's rows count once: later windows of the same dataset carry zero usage. */
function harness(data: Record<string, unknown[] | 'error'>, vars: Partial<Env> = {}, now = NOW) {
  const ingested: Finding[] = [];
  const reconciled: string[] = [];
  const seen = new Set<string>();
  const sink: Sink = {
    async ingestMany(fs) {
      ingested.push(...fs);
      return { raised: fs.length, deduped: 0 };
    },
    async resolveFinding() {
      return true;
    },
    async reconcile(_s, kind) {
      reconciled.push(kind);
      return 0;
    },
    async lastPassAt() {
      return null;
    },
  };
  const fetchImpl = (async (_u: RequestInfo | URL, init?: RequestInit) => {
    const query = JSON.parse(String(init?.body)).query as string;
    const dataset = /accountTag:\$acc\}\)\{(\w+)\(/.exec(query)![1]!;
    const d = data[dataset]!;
    if (d === 'error') return Response.json({ data: null, errors: [{ message: 'unknown field' }] });
    const first = !seen.has(dataset);
    seen.add(dataset);
    const zero = JSON.parse(JSON.stringify(d), (k, v) => (typeof v === 'number' && k !== 'cpuTimeP50' ? 0 : v)) as unknown[];
    return Response.json({ data: { viewer: { accounts: [{ [dataset]: first ? d : zero }] } } });
  }) as typeof fetch;
  const ctx: WatchCtx = { env: { ...env, CF_API_TOKEN: 't', CF_ACCOUNT_ID: 'a'.repeat(32), COST_CYCLE_DAY: '10', ...vars } as Env, sink, now, fetchImpl };
  const budget = () => ingested.filter((f) => f.kind === 'cost-budget');
  return { ingested, reconciled, budget, run: () => (seen.clear(), watchCostMeter(ctx)) };
}
const withRequests = (n: number) => ({ ...quiet(), workersInvocationsAdaptive: [{ sum: { requests: n }, quantiles: { cpuTimeP50: 0 }, dimensions: { scriptName: 'ebda-storefront' } }] });
// budget at 100 stores = $10; $0.30 per million above 10 M requests
const AT_60_PCT = 30 * M; // $6
const AT_90_PCT = 40 * M; // $9
const AT_120_PCT = 50 * M; // $12

beforeEach(async () => {
  for (const k of ['cost-meter:sent:2026-12-10', 'cost-meter:sent:2027-01-10', 'cost-meter:last']) await env.EVENTS.delete(k);
  await recordStoreCount(env as Env, 100, NOW);
});

describe('billing period', () => {
  it('starts on the cycle day, across a year end', () => {
    expect(billingPeriod(Date.UTC(2026, 11, 22), 10)).toEqual({ start: Date.UTC(2026, 11, 10), end: Date.UTC(2027, 0, 10) });
    expect(billingPeriod(Date.UTC(2027, 0, 9), 10)).toEqual({ start: Date.UTC(2026, 11, 10), end: Date.UTC(2027, 0, 10) });
  });
});

describe('cost-meter', () => {
  it('a quiet month says nothing and is a floor, not "all fine"', async () => {
    const h = harness(quiet());
    expect(await h.run()).toMatchObject({ state: 'floor', totalUsd: 0, budgetUsd: 10, unread: [] });
    expect(h.ingested).toEqual([]);
  });
  it('alerts at 50, 80 and 100 percent, each once a period, and names the service', async () => {
    const titles: string[] = [];
    for (const n of [AT_60_PCT, AT_60_PCT, AT_90_PCT, AT_90_PCT, AT_120_PCT, AT_120_PCT]) {
      const h = harness(withRequests(n));
      await h.run();
      titles.push(...h.budget().map((f) => f.title));
      expect(h.reconciled).toEqual([]); // a sent level is never settled, so it cannot reopen and page again
    }
    expect(titles.map((t) => /passed (\d+)%/.exec(t)![1])).toEqual(['50', '80', '100']);
    expect(titles[0]).toContain('workerRequests $6.00 (ebda-storefront)');
    expect(titles[0]).toContain('Store: not known');
  });
  it('a jump past all three sends one message; the next period starts again', async () => {
    const h = harness(withRequests(AT_120_PCT));
    await h.run();
    await h.run();
    expect(h.budget().map((f) => f.key)).toEqual(['cost-meter:2026-12-10:100']);
    await recordStoreCount(env as Env, 100, Date.UTC(2027, 0, 12));
    const next = harness(withRequests(AT_60_PCT), {}, Date.UTC(2027, 0, 12));
    await next.run();
    expect(next.budget().map((f) => f.key)).toEqual(['cost-meter:2027-01-10:50']);
  });
  it('the alert reaches Ahmad and never halts the hands', () => {
    expect(classifyFinding({ source: 'watcher', kind: 'cost-budget', key: 'k', title: 't' })).toMatchObject({ lane: 'digest', alert: true });
    expect(HALT_KINDS.has('cost-budget')).toBe(false);
  });
  it('no token: unknown, never 0', async () => {
    const h = harness(quiet(), { CF_API_TOKEN: undefined });
    expect(await h.run()).toMatchObject({ state: 'unknown', totalUsd: null, percent: null });
    expect(h.ingested).toMatchObject([{ kind: 'monitor-unconfigured' }]);
  });
  it('no store count, a zero one or a stale one: the spend is not judged against an invented budget', async () => {
    for (const set of [() => env.EVENTS.delete('platform:active-stores'), () => recordStoreCount(env as Env, 0, NOW), () => recordStoreCount(env as Env, 100, NOW - 4 * 86_400_000)]) {
      await set();
      const h = harness(withRequests(AT_120_PCT));
      expect(await h.run()).toMatchObject({ state: 'unknown', budgetUsd: null, percent: null });
      expect(h.budget()).toEqual([]);
      expect(h.ingested).toMatchObject([{ kind: 'monitor-unconfigured' }]);
    }
  });
  it('the Store API posts the count with the ingest token; anything else is refused', async () => {
    const post = (body: unknown, auth = 'Bearer test-ingest-token') => SELF.fetch('https://brain.test/platform-stats', { method: 'POST', headers: { Authorization: auth }, body: JSON.stringify(body) });
    expect((await post({ activeStores: 7 }, 'Bearer nope')).status).toBe(401);
    expect((await post({ activeStores: '7' })).status).toBe(400);
    expect((await post({ activeStores: 7 })).status).toBe(200);
    expect(JSON.parse((await env.EVENTS.get('platform:active-stores'))!)).toMatchObject({ count: 7 });
  });
  it('API errors and empty datasets: unknown and reported, never 0', async () => {
    const failed = Object.fromEntries(Object.keys(quiet()).map((k) => [k, 'error' as const]));
    const empty = Object.fromEntries(Object.keys(quiet()).map((k) => [k, [] as unknown[]]));
    for (const data of [failed, empty]) {
      const h = harness(data);
      const r = await h.run();
      expect(r).toMatchObject({ state: 'unknown', totalUsd: null, percent: null });
      expect(r.unread).toHaveLength(9);
      expect(h.ingested.every((f) => f.kind === 'watcher-error')).toBe(true);
    }
  });
  it('a KV action name it does not know is unknown, not four zeros', async () => {
    const h = harness({ ...quiet(), kvOperationsAdaptiveGroups: [{ sum: { requests: 100 }, dimensions: { actionType: 'READ' } }] });
    const r = await h.run();
    expect(r.unread).toEqual(['kv']);
    expect(r.lines.some((l) => l.meter.startsWith('kv'))).toBe(false);
  });
  it('one unreadable dataset does not switch the others off: a level the rest reaches still alerts', async () => {
    const h = harness({ ...withRequests(AT_60_PCT), d1AnalyticsAdaptiveGroups: 'error' });
    expect(await h.run()).toMatchObject({ state: 'floor', unread: ['d1'] });
    expect(h.budget()).toHaveLength(1);
  });
});
