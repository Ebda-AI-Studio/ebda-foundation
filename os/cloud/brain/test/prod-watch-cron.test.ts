// AIOS-7: the primary prod-watch probes run on the brain tick. Must fire: two failing runs in a row open probe:<name> as a finding and
// send ONE Telegram P1; recovery resolves it. Must not fire: a healthy run sends nothing; a run inside 10 min of the last is skipped;
// the GitHub run's log-rule findings are never resolved from here.
import { env } from 'cloudflare:workers';
import { describe, expect, it } from 'vitest';
import { brainStub } from '../src/index';
import { PROD_WATCH_INTERVAL_MS, probeOne, runProdWatch } from '../src/prod-watch';
import type { Env } from '../src/env';

const on = { ...(env as unknown as Env), PROD_WATCH_ON_BRAIN: '1' } as Env;
const fakeFetch = (down: Set<string>, tg: string[], fxAgeHours: number | null = 1.5) =>
  (async (input: RequestInfo | URL) => {
    const u = String(input instanceof Request ? input.url : input);
    if (u.includes('api.telegram.org')) {
      tg.push(u);
      return Response.json({ ok: true, result: { message_id: 1 } });
    }
    const host = new URL(u).host;
    // the old shop address only forwards to the same shop on myebda.com (os/config/prod-watch.json demo-store-old-address)
    if (host === 'storedemo-souq.ebda.app') return new Response(null, { status: 302, headers: { location: `https://storedemo-souq.myebda.com${new URL(u).pathname}` } });
    if ([...down].some((d) => host.startsWith(d))) return new Response('down', { status: 503 });
    if (host.startsWith('wa.')) return Response.json({ ok: true, fxObsDay: '2026-11-12', fxAgeHours }); // the FX watchdog reads fxAgeHours
    // every probe in os/config/prod-watch.json expects 200 and some check the body for the brand / ok
    return new Response('ebda "status":"ok" "ok":true data-zone=x', { status: 200 });
  }) as typeof fetch;

describe('prod-watch on the brain cron', () => {
  it('off unless PROD_WATCH_ON_BRAIN=1', async () => {
    expect(await runProdWatch({ ...on, PROD_WATCH_ON_BRAIN: '0' } as Env, brainStub(env), Date.now(), fakeFetch(new Set(), []))).toBeNull();
  });

  it('down twice -> one P1 message + an open probe finding; inside 10 min -> skipped; recovery resolves; log findings untouched', async () => {
    const brain = brainStub(env);
    await brain.ingestMany([{ source: 'prod-watch', kind: 'prod-5xx', key: 'storefront-5xx', title: 'from the GitHub run' }], Date.now());
    const tg: string[] = [];
    let t = Date.now() + 365 * 86_400_000; // clear of any earlier run's KV gate
    const healthy = await runProdWatch(on, brain, t, fakeFetch(new Set(), tg));
    expect(healthy).toMatchObject({ failing: 0, messages: 0 });
    expect(await runProdWatch(on, brain, t + 60_000, fakeFetch(new Set(['api.']), tg))).toBeNull(); // not due
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(['api.']), tg))).toMatchObject({ failing: 1, messages: 0 }); // streak 1 < budget 2
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(['api.']), tg))).toMatchObject({ failing: 1, messages: 1 }); // must fire
    expect(tg.length).toBe(1);
    let s = await brain.state();
    expect(s.findings.recent.find((f) => f.title.startsWith('api down'))?.status).not.toBe('resolved');
    t += PROD_WATCH_INTERVAL_MS;
    await runProdWatch(on, brain, t, fakeFetch(new Set(), tg)); // recovered: "resolved" message + finding resolved
    s = await brain.state();
    expect(s.findings.recent.find((f) => f.title.startsWith('api down'))?.status).toBe('resolved');
    expect(s.findings.recent.find((f) => f.title === 'from the GitHub run')?.status).not.toBe('resolved'); // must not fire
    expect(typeof s.sources.prodWatchCfSeenAt).toBe('number');
  });

  it('old shop address: 302 or 301 to the same shop on myebda.com is healthy; wrong target, 200, 404, 500 fail; the shop itself must answer 200', async () => {
    const cfg = (await import('../../../config/prod-watch.json')).default as { probes: Array<Record<string, unknown> & { name: string; url: string }> };
    const old = cfg.probes.find((p) => p.name === 'demo-store-old-address')!;
    const shop = cfg.probes.find((p) => p.name === 'demo-store-ar')!;
    expect(shop.url).toBe('https://storedemo-souq.myebda.com/ar');
    const reply = (status: number, location?: string) => (async () => new Response(status === 200 ? 'data-zone=x' : null, { status, headers: location ? { location } : {} })) as unknown as typeof fetch;
    const run = (p: typeof old, status: number, location?: string) => probeOne(p as never, 5000, reply(status, location));
    const good = 'https://storedemo-souq.myebda.com/ar';
    expect((await run(old, 302, good)).ok).toBe(true);
    expect((await run(old, 301, good)).ok).toBe(true); // next week's permanent forward must not alarm
    expect((await run(old, 302, 'https://storedemo-souq.myebda.com/en')).ok).toBe(false); // wrong target
    expect((await run(old, 302, 'https://other-shop.myebda.com/ar')).ok).toBe(false);
    expect((await run(old, 200)).ok).toBe(false);
    expect((await run(old, 404)).error).toBe('HTTP 404');
    expect((await run(old, 500)).error).toBe('HTTP 500');
    expect((await run(shop, 200)).ok).toBe(true);
    expect((await run(shop, 302, good)).ok).toBe(false);
  });

  it('FX watchdog: wa /health fxAgeHours > 48 sends ONE P1 (deduped) and a fresh rate resolves it; null is no data only before 2026-11-14', async () => {
    const brain = brainStub(env);
    const tg: string[] = [];
    let t = Date.now() + 730 * 86_400_000; // after the 2026-11-14 cut-off and clear of earlier runs' KV gate
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(), tg, 72))).toMatchObject({ failing: 0, messages: 1 }); // stale FX: no failure streak, alerts at once
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(), tg, 73))).toMatchObject({ messages: 0 }); // deduped
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(), tg, 2))).toMatchObject({ messages: 1 }); // resolved
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, fakeFetch(new Set(), tg, null))).toMatchObject({ messages: 1 }); // null after the cut-off alerts too
  });

  it('frugal monitoring: the demo shop probes run hourly, host probes every 10 min', async () => {
    const brain = brainStub(env);
    const hits: string[] = [];
    const inner = fakeFetch(new Set(), []);
    const counting = ((input: RequestInfo | URL, init?: RequestInit) => {
      const u = String(input instanceof Request ? input.url : input);
      if (new URL(u).host !== 'api.telegram.org') hits.push(new URL(u).host);
      return inner(input, init);
    }) as typeof fetch;
    const shopHits = () => hits.filter((h) => h.startsWith('storedemo-souq')).length;
    let t = Date.now() + 1095 * 86_400_000; // a clean KV window: no earlier test gated these keys
    const first = await runProdWatch(on, brain, t, counting);
    expect(shopHits()).toBe(3); // first run: shop ar, shop en, old address
    hits.length = 0;
    t += PROD_WATCH_INTERVAL_MS;
    const second = await runProdWatch(on, brain, t, counting);
    expect(shopHits()).toBe(0); // 10 min later: skipped
    expect(second!.probes).toBe(first!.probes - 3); // every host probe still ran
    t += 50 * 60_000; // an hour after the first run
    await runProdWatch(on, brain, t, counting);
    expect(shopHits()).toBe(3);
  });

  it('a skipped hourly probe is unknown, not healthy: its open alert stays open until a run that really looked', async () => {
    const brain = brainStub(env);
    const tg: string[] = [];
    const healthy = fakeFetch(new Set(), tg);
    // only the Arabic shop page is down, so exactly one probe alerts
    const arDown = ((input: RequestInfo | URL, init?: RequestInit) => {
      const u = String(input instanceof Request ? input.url : input);
      return u.startsWith('https://storedemo-souq.myebda.com/ar') ? Promise.resolve(new Response('down', { status: 503 })) : healthy(input, init);
    }) as typeof fetch;
    let t = Date.now() + 1460 * 86_400_000;
    await runProdWatch(on, brain, t, arDown); // streak 1
    t += 60 * 60_000;
    expect(await runProdWatch(on, brain, t, arDown)).toMatchObject({ failing: 1, messages: 1 }); // streak 2: P1 + finding
    const open = async () => (await brain.state()).findings.recent.find((f) => f.title.startsWith('demo-store-ar down'))?.status;
    expect(await open()).not.toBe('resolved');
    t += PROD_WATCH_INTERVAL_MS;
    await runProdWatch(on, brain, t, healthy); // shop probes skipped this run, even though the fake shop is healthy
    expect(await open()).not.toBe('resolved'); // fails when a skipped probe is treated as healthy
    t += 50 * 60_000;
    await runProdWatch(on, brain, t, healthy); // hourly probe looks again: healthy
    expect(await open()).toBe('resolved');
  });
});
