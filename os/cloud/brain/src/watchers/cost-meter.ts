// cost-meter watcher (daily, COST-BOUNDED-1216 / BILL-CAP-1221): what the Cloudflare account has cost so far in this billing
// period against a budget of COST_CAP_PER_100_STORES_USD (10) x active stores (posted by the Store API) / 100. One alert at 50, 80 and 100 percent, each
// once per period. Reads the GraphQL Analytics API with a read-only token (permission: Account > Account Analytics > Read);
// prices come from the one table in packages/foundation/src/cf-cost.ts.
//  - The bill is account-wide (the included amounts are too), so Workers of other businesses on the account are in the figure.
//  - The figure is a FLOOR: NOT_COUNTED lists what no documented dataset gives. So this watcher can say "over", never "under".
//  - A missing token or store count, an API error, or a dataset with no rows is `unknown`: a finding, never a 0 and never "fine".
//  - Store: the documented datasets have no per-store split, so an alert names the service and its top script / database / bucket.
// Dataset and field names follow each product's metrics page (and the Containers GraphQL tutorial) as read on 2026-12-22; they are
// NOT VERIFIED against a live account: the first run with the token must show readings, and a watcher-error there means a name.
import { CF_PRICES_CHECKED, overageUsd, R2_CLASS_A, R2_FREE, type CfMeter } from '../../../../../packages/foundation/src/cf-cost';
import { clearError, finding, graphql, isSet, numVar, reportError, reportUnconfigured, WATCHER_SOURCE, WatcherError, type WatchCtx } from './common';

export const ID = 'cost-meter';
export const INTERVAL_MS = 24 * 60 * 60 * 1000;
export const LEVELS = [50, 80, 100] as const;
export const DEFAULT_CAP_PER_100_STORES_USD = 10;
export const NOT_COUNTED = ['Durable Object duration and SQLite rows/storage', 'Workers AI neurons', 'KV storage', 'Analytics Engine'];
const GQL = 'https://api.cloudflare.com/client/v4/graphql';
const DAY = 86_400_000;
const CHUNK_DAYS = 7;
const PAGE = 10_000;
const GB = 1e9;
const KV_ACTIONS = ['read', 'write', 'delete', 'list'] as const;

type Row = { sum?: Record<string, unknown>; max?: Record<string, unknown>; quantiles?: Record<string, unknown>; dimensions?: Record<string, unknown> };
export interface Line { meter: CfMeter; used: number; usd: number; top?: string }
export interface Reading {
  state: 'unknown' | 'floor';
  periodStart: string;
  totalUsd: number | null;
  budgetUsd: number | null;
  percent: number | null;
  lines: Line[];
  unread: string[];
}

/** The billing period holding `now`: it starts on `day` of a month (the account's renewal day, 1 to 28), 00:00 UTC. */
export function billingPeriod(now: number, day: number): { start: number; end: number } {
  const d = Math.min(Math.max(Math.trunc(day), 1), 28);
  const t = new Date(now);
  const m = t.getUTCDate() >= d ? t.getUTCMonth() : t.getUTCMonth() - 1;
  return { start: Date.UTC(t.getUTCFullYear(), m, d), end: Date.UTC(t.getUTCFullYear(), m + 1, d) };
}

const isoDay = (t: number) => new Date(t).toISOString().slice(0, 10);

/** All rows of a dataset between `from` and now, in windows of 7 days. No rows at all is an error: it is unknown, not zero. */
async function rows(ctx: WatchCtx, dataset: string, select: string, by: 'date' | 'datetime', from: number): Promise<Row[]> {
  const type = by === 'date' ? 'Date!' : 'Time!';
  const query = `query($acc:String!,$since:${type},$until:${type}){viewer{accounts(filter:{accountTag:$acc}){${dataset}(limit:${PAGE},filter:{${by}_geq:$since,${by}_leq:$until}){${select}}}}}`;
  const out: Row[] = [];
  for (let a = from; a <= ctx.now; a += CHUNK_DAYS * DAY) {
    const next = a + CHUNK_DAYS * DAY;
    // both ends are inclusive: a window stops one day (date) or one second (datetime) before the next one starts
    const since = by === 'date' ? isoDay(a) : new Date(a).toISOString();
    const until = by === 'date' ? isoDay(Math.min(next - DAY, ctx.now)) : new Date(Math.min(next - 1000, ctx.now)).toISOString();
    const d = await graphql(ctx, GQL, ctx.env.CF_API_TOKEN!, query, { acc: ctx.env.CF_ACCOUNT_ID, since, until });
    const got = d.viewer?.accounts?.[0]?.[dataset];
    if (!Array.isArray(got)) throw new WatcherError(`dataset ${dataset} missing from the answer`);
    if (got.length >= PAGE) throw new WatcherError(`dataset ${dataset} answer is cut off at ${PAGE} rows`);
    out.push(...(got as Row[]));
  }
  if (!out.length) throw new WatcherError(`dataset ${dataset} has no rows: unknown`);
  return out;
}

function num(o: Record<string, unknown> | undefined, field: string): number {
  const v = o?.[field];
  if (typeof v !== 'number' || !Number.isFinite(v)) throw new WatcherError(`field ${field} missing from the answer`);
  return v;
}
const add = (m: Map<string, number>, k: unknown, v: number) => m.set(String(k ?? ''), (m.get(String(k ?? '')) ?? 0) + v);
const total = (m: Map<string, number>) => [...m.values()].reduce((a, v) => a + v, 0);
const biggest = (m: Map<string, number>) => [...m].sort((a, b) => b[1] - a[1])[0]?.[0] || undefined;
const line = (meter: CfMeter, used: number, top?: string): Line => ({ meter, used, usd: overageUsd(meter, used), ...(top ? { top } : {}) });

interface Period { start: number; elapsed: number }

/** One entry per dataset; each returns its meters, or throws (= those meters are unknown). */
const READS: Array<[string, (ctx: WatchCtx, p: Period) => Promise<Line[]>]> = [
  ['workers', async (ctx, p) => {
    const req = new Map<string, number>();
    const cpu = new Map<string, number>();
    for (const r of await rows(ctx, 'workersInvocationsAdaptive', 'sum{requests} quantiles{cpuTimeP50} dimensions{scriptName}', 'datetime', p.start)) {
      const n = num(r.sum, 'requests');
      add(req, r.dimensions?.scriptName, n);
      // no documented CPU total: requests x the MEDIAN CPU time (microseconds) stands for it, and reads low when a few requests are heavy
      add(cpu, r.dimensions?.scriptName, (n * num(r.quantiles, 'cpuTimeP50')) / 1000);
    }
    return [line('workerRequests', total(req), biggest(req)), line('workerCpuMs', total(cpu), biggest(cpu))];
  }],
  ['durable-objects', async (ctx, p) => {
    const got = await rows(ctx, 'durableObjectsInvocationsAdaptiveGroups', 'sum{requests}', 'date', p.start);
    return [line('doRequests', got.reduce((a, r) => a + num(r.sum, 'requests'), 0))];
  }],
  ['d1', async (ctx, p) => {
    const read = new Map<string, number>();
    const written = new Map<string, number>();
    for (const r of await rows(ctx, 'd1AnalyticsAdaptiveGroups', 'sum{rowsRead rowsWritten} dimensions{databaseId}', 'date', p.start)) {
      add(read, r.dimensions?.databaseId, num(r.sum, 'rowsRead'));
      add(written, r.dimensions?.databaseId, num(r.sum, 'rowsWritten'));
    }
    return [line('d1RowsRead', total(read), biggest(read)), line('d1RowsWritten', total(written), biggest(written))];
  }],
  ['d1-storage', async (ctx, p) => stored(ctx, p, 'd1StorageGb', 'd1StorageAdaptiveGroups', 'databaseId', ['databaseSizeBytes'], 'date')],
  ['kv', async (ctx, p) => {
    const by = new Map<string, number>();
    for (const r of await rows(ctx, 'kvOperationsAdaptiveGroups', 'sum{requests} dimensions{actionType}', 'date', p.start)) {
      const action = String(r.dimensions?.actionType ?? '');
      // an action name we do not know means the four counts below would read 0 for the wrong reason
      if (!(KV_ACTIONS as readonly string[]).includes(action)) throw new WatcherError(`unknown KV actionType ${action.slice(0, 40)}`);
      add(by, action, num(r.sum, 'requests'));
    }
    return KV_ACTIONS.map((a) => line(`kv${a[0]!.toUpperCase()}${a.slice(1)}s` as CfMeter, by.get(a) ?? 0));
  }],
  ['r2', async (ctx, p) => {
    let a = 0;
    let b = 0;
    for (const r of await rows(ctx, 'r2OperationsAdaptiveGroups', 'sum{requests} dimensions{actionType}', 'datetime', p.start)) {
      const action = String(r.dimensions?.actionType ?? '');
      const n = num(r.sum, 'requests');
      if (R2_FREE.includes(action)) continue;
      if (R2_CLASS_A.includes(action)) a += n;
      else b += n;
    }
    return [line('r2ClassA', a), line('r2ClassB', b)];
  }],
  ['r2-storage', async (ctx, p) => stored(ctx, p, 'r2StorageGb', 'r2StorageAdaptiveGroups', 'bucketName', ['payloadSize', 'metadataSize'], 'datetime')],
  ['queues', async (ctx, p) => {
    const got = await rows(ctx, 'queueMessageOperationsAdaptiveGroups', 'sum{billableOperations}', 'datetime', p.start);
    return [line('queueOps', got.reduce((s, r) => s + num(r.sum, 'billableOperations'), 0))];
  }],
  ['containers', async (ctx, p) => {
    const got = await rows(ctx, 'containersUsageAdaptiveGroups', 'sum{cpuTimeSec allocatedMemory allocatedDisk}', 'date', p.start);
    const s = (f: string) => got.reduce((a, r) => a + num(r.sum, f), 0);
    return [line('containerVcpuSec', s('cpuTimeSec')), line('containerMemoryGibSec', s('allocatedMemory') / 2 ** 30), line('containerDiskGbSec', s('allocatedDisk') / GB)];
  }],
];

/** Storage is billed per GB-month: today's size (the biggest reading per database / bucket since yesterday) for the part of the period gone. */
async function stored(ctx: WatchCtx, p: Period, meter: CfMeter, dataset: string, dim: string, fields: string[], by: 'date' | 'datetime'): Promise<Line[]> {
  const size = new Map<string, number>();
  for (const r of await rows(ctx, dataset, `max{${fields.join(' ')}} dimensions{${dim}}`, by, ctx.now - DAY)) {
    const k = String(r.dimensions?.[dim] ?? '');
    size.set(k, Math.max(size.get(k) ?? 0, fields.reduce((a, f) => a + num(r.max, f), 0)));
  }
  const gb = total(size) / GB;
  return [{ meter, used: gb, usd: overageUsd(meter, gb) * p.elapsed, ...(biggest(size) ? { top: biggest(size) } : {}) }];
}

const money = (v: number) => `$${v.toFixed(2)}`;

export async function watchCostMeter(ctx: WatchCtx): Promise<Reading> {
  const { start, end } = billingPeriod(ctx.now, numVar(ctx.env.COST_CYCLE_DAY, 1));
  const periodStart = isoDay(start);
  const reading: Reading = { state: 'unknown', periodStart, totalUsd: null, budgetUsd: null, percent: null, lines: [], unread: [] };
  const save = async () => {
    await ctx.env.EVENTS.put(`${ID}:last`, JSON.stringify({ at: ctx.now, ...reading }));
    return reading;
  };
  if (!isSet(ctx.env.CF_API_TOKEN) || !isSet(ctx.env.CF_ACCOUNT_ID)) {
    await reportUnconfigured(ctx, ID, 'CF_API_TOKEN + CF_ACCOUNT_ID');
    return save();
  }
  await closePrevious(ctx, isoDay(billingPeriod(start - 1, numVar(ctx.env.COST_CYCLE_DAY, 1)).start));
  const period = { start, elapsed: (ctx.now - start) / (end - start) };
  for (const [name, read] of READS) {
    try {
      reading.lines.push(...(await read(ctx, period)));
      await clearError(ctx, ID, name);
    } catch (e) {
      reading.unread.push(name);
      await reportError(ctx, ID, name, e);
    }
  }
  if (reading.lines.length) reading.totalUsd = reading.lines.reduce((a, l) => a + l.usd, 0);
  const stores = await activeStores(ctx);
  if (!stores) {
    await reportUnconfigured(ctx, ID, 'a store count from the Store API (POST /platform-stats, newer than 3 days; no count = no budget)');
    return save();
  }
  reading.budgetUsd = (numVar(ctx.env.COST_CAP_PER_100_STORES_USD, DEFAULT_CAP_PER_100_STORES_USD) * stores) / 100;
  if (reading.totalUsd === null) return save();
  reading.state = 'floor';
  reading.percent = (reading.totalUsd / reading.budgetUsd) * 100;
  await alert(ctx, reading, stores);
  return save();
}

const STORES_KEY = 'platform:active-stores';
const STORES_MAX_AGE_MS = 3 * DAY;

/** The Store API posts its live count (POST /platform-stats): nobody types a number here that would go stale. */
export async function recordStoreCount(env: WatchCtx['env'], count: number, now: number): Promise<void> {
  await env.EVENTS.put(STORES_KEY, JSON.stringify({ count, at: now }));
}

/** The last posted count, or 0 (= unknown) when there is none, it is zero, or it is older than 3 days. */
async function activeStores(ctx: WatchCtx): Promise<number> {
  const v = JSON.parse((await ctx.env.EVENTS.get(STORES_KEY)) ?? 'null') as { count?: unknown; at?: unknown } | null;
  if (!v || typeof v.count !== 'number' || typeof v.at !== 'number' || ctx.now - v.at > STORES_MAX_AGE_MS) return 0;
  return v.count > 0 ? v.count : 0;
}

/** A period that ended: close its alerts, so they do not stay listed. Their keys are never raised again, so this cannot re-page. */
async function closePrevious(ctx: WatchCtx, periodStart: string): Promise<void> {
  const key = `${ID}:sent:${periodStart}`;
  const sent = await ctx.env.EVENTS.get(key);
  if (!sent) return;
  for (const level of JSON.parse(sent) as number[]) await ctx.sink.resolveFinding({ source: WATCHER_SOURCE, kind: 'cost-budget', key: `${ID}:${periodStart}:${level}` }, 'billing period ended', ctx.now);
  await ctx.env.EVENTS.delete(key);
}

/** One message per level and period. Several levels passed at once send the highest only; all of them count as sent. */
async function alert(ctx: WatchCtx, r: Reading, stores: number): Promise<void> {
  const key = `${ID}:sent:${r.periodStart}`;
  const sent = (JSON.parse((await ctx.env.EVENTS.get(key)) ?? '[]') as number[]).filter((n) => Number.isFinite(n));
  const passed = LEVELS.filter((l) => r.percent! >= l);
  const fresh = passed.filter((l) => !sent.includes(l));
  if (!fresh.length) return;
  const level = Math.max(...fresh);
  const top = [...r.lines].sort((a, b) => b.usd - a.usd)[0]!;
  const title = `Cloudflare cost passed ${level}% of budget: at least ~${money(r.totalUsd!)} of ${money(r.budgetUsd!)} (${stores} stores). Top: ${top.meter} ${money(top.usd)}${top.top ? ` (${top.top})` : ''}. Store: not known`;
  await ctx.sink.ingestMany(
    [finding(ID, 'cost-budget', r.periodStart, String(level), title, {
      severity: level >= 80 ? 'P1' : 'P2',
      detail: {
        periodStart: r.periodStart,
        totalUsd: Number(r.totalUsd!.toFixed(2)),
        budgetUsd: Number(r.budgetUsd!.toFixed(2)),
        services: r.lines.filter((l) => l.usd > 0).map((l) => `${l.meter} ${money(l.usd)}${l.top ? ` (${l.top})` : ''}`),
        store: 'unknown: Cloudflare analytics has no per-store split',
        unread: r.unread,
        notCounted: NOT_COUNTED,
        pricesChecked: CF_PRICES_CHECKED,
      },
    })],
    ctx.now,
  );
  await ctx.env.EVENTS.put(key, JSON.stringify([...new Set([...sent, ...passed])]), { expirationTtl: 70 * 86_400 });
}
