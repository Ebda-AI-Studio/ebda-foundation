// cf-usage watcher (daily, F-05): the products that bill and that nothing else measures: Durable Objects (requests, rows written), KV
// (writes), Containers (vCPU-seconds) and Workers requests, read from the Cloudflare GraphQL Analytics API for the last 24 h.
//  - A stop is a `cf-usage-stop` finding, which halts the hands (F-01) and sends ONE p1 message; a warn (50 %) is a digest item. Two things stop:
//      1. MONEY: the estimated month of the WHOLE account at or above CF_STOP_USD;
//      2. the OS's OWN use per day: requests to the brain Worker, and container vCPU-minutes (only the hands use containers).
//    A COUNT over the whole account is no stop: the shops' traffic is in it. 33,000 Durable Object requests a day was one; the shops made 212,062
//    (about $0.80 a month), so the hands were halted every day (2026-12-02). CF_DO_REQUESTS_DAY / CF_KV_WRITES_DAY still set such a limit on purpose.
//  - The last reading is stored as the digest's "Footprint (24 h)" line. A dataset that is missing, a GraphQL 200 + `errors`, or a
//    network failure is a watcher-error and the footprint is `unknown`; it is NEVER recorded as 0.
// Dataset and field names follow the Cloudflare docs; they are NOT VERIFIED against a live account (ruling RR-cf-usage): the first
// deploy must show a real footprint line, and `unknown` there means a field name needs fixing, not that usage is zero.
import { clearError, finding, graphql, isSet, numVar, reportError, reportUnconfigured, settle, type WatchCtx } from './common';

export const ID = 'cf-usage';
export const INTERVAL_MS = 24 * 60 * 60 * 1000;
const GQL = 'https://api.cloudflare.com/client/v4/graphql';

/** containerVcpuMin: the included amount per day. ownRequests: far above the brain's crons, polls and webhooks, far below a loop. */
export const DEFAULTS = { containerVcpuMin: 12.5, ownRequests: 100_000, warnUsd: 10, stopUsd: 20 };
/** the brain's own Worker name (wrangler.jsonc `name`; test/hands-repair.test.ts keeps the two equal) */
export const OWN_WORKER = 'ebda-os-brain';

/**
 * Estimated monthly overage in USD from one day's footprint (x30), at Cloudflare's published rates above the Workers Paid included amounts:
 * DO requests $0.15/M over 1M and rows written $1/M over 50M (read in the docs again on 2026-12-08), KV writes $5/M over 1M, Workers requests $0.30/M over 10M, container vCPU $0.000020/s over 375 vCPU-min,
 * memory $0.0000025/GiB-s over 25 GiB-h (standard-1: 4 GiB, half a vCPU), disk $0.00000007/GB-s over 200 GB-h (8 GB). ESTIMATE (ruling RR-cf-usage).
 * Ahmad's Cloudflare budget alerts are $10 (warn) and $20 (stop); the brain's own dollar thresholds default to the same two numbers, so the
 * halt trips at or before the alert, not after it. NOT in the estimate: Durable Object duration ($12.50/M GB-s), which no reading here gives;
 * Cloudflare's own alerts cover it.
 */
export function estimateMonthlyUsd(d: { doRequests?: number | null; doRowsWritten?: number | null; kvWrites?: number | null; workersRequests?: number | null; containerVcpuSec?: number | null }): number {
  const over = (v: number, included: number) => Math.max(0, v - included);
  const doReq = (d.doRequests ?? 0) * 30;
  const kv = (d.kvWrites ?? 0) * 30;
  const wk = (d.workersRequests ?? 0) * 30;
  const vcpuSec = (d.containerVcpuSec ?? 0) * 30;
  const containerSec = vcpuSec * 2; // standard-1 = half a vCPU
  return (
    (over(doReq, 1_000_000) / 1e6) * 0.15 +
    over((d.doRowsWritten ?? 0) * 30, 50_000_000) / 1e6 +
    (over(kv, 1_000_000) / 1e6) * 5 +
    (over(wk, 10_000_000) / 1e6) * 0.3 +
    over(vcpuSec, 375 * 60) * 0.00002 +
    over(containerSec * 4, 25 * 3600) * 0.0000025 +
    over(containerSec * 8, 200 * 3600) * 0.00000007
  );
}

const q = (dataset: string, sum: string, extraFilter = '') => `query($acc:String!,$since:Time!,$until:Time!){viewer{accounts(filter:{accountTag:$acc}){${dataset}(limit:1000,filter:{datetime_geq:$since,datetime_leq:$until${extraFilter}}){sum{${sum}}}}}}`;

async function total(ctx: WatchCtx, dataset: string, sum: string, extraFilter = ''): Promise<number> {
  const d = await graphql(ctx, GQL, ctx.env.CF_API_TOKEN!, q(dataset, sum, extraFilter), { acc: ctx.env.CF_ACCOUNT_ID, since: new Date(ctx.now - 24 * 3600_000).toISOString(), until: new Date(ctx.now).toISOString() });
  const rows = d.viewer?.accounts?.[0]?.[dataset];
  if (!Array.isArray(rows)) throw new Error(`dataset ${dataset} missing from the answer`);
  return rows.reduce((a: number, r: { sum?: Record<string, number> }) => a + Number(r.sum?.[sum] ?? 0), 0);
}

export async function watchCfUsage(ctx: WatchCtx): Promise<{ footprint: Record<string, number | null> }> {
  if (!isSet(ctx.env.CF_API_TOKEN) || !isSet(ctx.env.CF_ACCOUNT_ID)) {
    await reportUnconfigured(ctx, ID, 'CF_API_TOKEN + CF_ACCOUNT_ID');
    return { footprint: {} };
  }
  const reads: Array<[string, () => Promise<number>]> = [
    ['doRequests', () => total(ctx, 'durableObjectsInvocationsAdaptiveGroups', 'requests')],
    ['doRowsWritten', () => total(ctx, 'durableObjectsPeriodicGroups', 'rowsWritten')],
    ['kvWrites', () => total(ctx, 'kvOperationsAdaptiveGroups', 'requests', ',actionType:"write"')],
    ['containerVcpuSec', () => total(ctx, 'containersUsageAdaptiveGroups', 'cpuTimeSec')],
    ['workersRequests', () => total(ctx, 'workersInvocationsAdaptive', 'requests')],
    ['ownRequests', () => total(ctx, 'workersInvocationsAdaptive', 'requests', `,scriptName:"${OWN_WORKER}"`)],
  ];
  const got: Record<string, number | null> = {};
  const failed: string[] = [];
  for (const [name, read] of reads) {
    try {
      got[name] = await read();
      await clearError(ctx, ID, name);
    } catch (e) {
      got[name] = null;
      failed.push(name);
      await reportError(ctx, ID, name, e);
    }
  }
  const sink = ctx.sink as unknown as { recordFootprint?: (f: Record<string, unknown>) => Promise<void> | void };
  if (failed.length) {
    await sink.recordFootprint?.({ at: ctx.now, unknown: true, note: `could not read ${failed.join(', ')}` });
  } else {
    await sink.recordFootprint?.({ at: ctx.now, unknown: false, estUsd: estimateMonthlyUsd(got), containerMin: (got.containerVcpuSec ?? 0) / 30 /* vCPU-s -> container-min at 1/2 vCPU */, doRequests: got.doRequests, doRowsWritten: got.doRowsWritten, kvWrites: got.kvWrites, workersRequests: got.workersRequests });
  }
  const limits: Array<[string, number | null, number, string]> = [
    ['do-requests', got.doRequests ?? null, numVar(ctx.env.CF_DO_REQUESTS_DAY, Infinity), 'Durable Object requests'],
    ['kv-writes', got.kvWrites ?? null, numVar(ctx.env.CF_KV_WRITES_DAY, Infinity), 'KV writes'],
    ['own-requests', got.ownRequests ?? null, DEFAULTS.ownRequests, 'requests to the OS brain itself'],
    ['container-vcpu', got.containerVcpuSec == null ? null : got.containerVcpuSec / 60, numVar(ctx.env.CF_CONTAINER_VCPU_MIN_DAY, DEFAULTS.containerVcpuMin), 'container vCPU-minutes'],
  ];
  const current = [];
  for (const [key, value, limit, label] of limits) {
    if (value === null) continue; // unknown is a watcher-error, never "under the limit"
    const lv = value >= limit ? 'stop' : value >= 0.5 * limit ? 'warn' : null;
    if (lv) current.push(finding(ID, `cf-usage-${lv}`, key, lv, `Cloudflare ${label}: ${Math.round(value)} in 24 h (${lv} at ${lv === 'stop' ? limit : Math.round(limit / 2)})`, { severity: lv === 'stop' ? 'P1' : 'P3' }));
  }
  // the dollar view: the estimated month at today's rate against Ahmad's own $10 / $20 Cloudflare alerts. Judged on whatever WAS
  // read: one unreadable dataset used to switch the money stop off, and a partial sum can only be too low, so a stop it reaches is real
  {
    const est = estimateMonthlyUsd(got);
    const stopUsd = numVar(ctx.env.CF_STOP_USD, DEFAULTS.stopUsd);
    const warnUsd = Math.min(numVar(ctx.env.CF_WARN_USD, DEFAULTS.warnUsd), stopUsd);
    const lv = est >= stopUsd ? 'stop' : est >= warnUsd ? 'warn' : null;
    if (lv) current.push(finding(ID, `cf-usage-${lv}`, 'est-usd', lv, `Cloudflare estimated spend ${failed.length ? 'at least ' : ''}$${est.toFixed(2)}/month at today's rate (${lv} at $${lv === 'stop' ? stopUsd : warnUsd})`, { severity: lv === 'stop' ? 'P1' : 'P3' }));
  }
  const complete = failed.length === 0;
  for (const kind of ['cf-usage-warn', 'cf-usage-stop']) await settle(ctx, ID, kind, current.filter((f) => f.kind === kind), complete);
  return { footprint: got };
}
