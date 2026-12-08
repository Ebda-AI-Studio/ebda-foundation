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

  // the shop pages of the config, the old address included
  const isShop = (u: string) => new URL(u).host.startsWith('storedemo-souq');
  /** fakeFetch with a switch per probe group; `said` collects the Telegram bodies, `shopLooks` counts the shop requests. */
  const world = () => {
    const w = { hostsDown: false, shopsDown: false, said: [] as string[], shopLooks: 0 };
    const healthy = fakeFetch(new Set(), []);
    const f = (async (input: RequestInfo | URL, init?: RequestInit) => {
      const u = String(input instanceof Request ? input.url : input);
      if (new URL(u).host === 'api.telegram.org') { w.said.push(String(init?.body)); return healthy(input, init); }
      if (isShop(u)) w.shopLooks++;
      return (isShop(u) ? w.shopsDown : w.hostsDown) ? new Response('down', { status: 503 }) : healthy(input, init);
    }) as typeof fetch;
    return { w, f };
  };
  const statusOf = async (title: string) => {
    const found = (await brainStub(env).state()).findings.recent.find((f) => f.title.startsWith(title));
    expect(found, `finding "${title}" exists`).toBeDefined();
    return found!.status;
  };
  const clean = () => env.EVENTS.delete('pw:state'); // each case starts without the alerts and streaks of the one before

  it('a skipped hourly probe is unknown: its open alert and the collected one stay open until a run that really looked', async () => {
    const brain = brainStub(env);
    const { w, f } = world();
    await clean();
    let t = Date.now() + 1460 * 86_400_000;
    await runProdWatch(on, brain, t, f); // healthy look: the shops are skipped for the next hour
    // open alerts without a failing streak here: the GitHub run writes findings of the same source, and a KV read can be stale
    const sent = { first: t, last: t, n: 1 };
    await env.EVENTS.put('pw:state', JSON.stringify({ streaks: {}, open: ['probe:all', 'probe:demo-store-ar'], sent: { 'probe:all': sent, 'probe:demo-store-ar': sent } }));
    await brain.ingestMany([
      { source: 'prod-watch', kind: 'prod-outage', key: 'probe:all', title: 'collected alert of another run' },
      { source: 'prod-watch', kind: 'prod-outage', key: 'probe:demo-store-ar', title: 'shop alert of another run' },
    ], t);
    w.shopLooks = 0;
    t += PROD_WATCH_INTERVAL_MS;
    expect(await runProdWatch(on, brain, t, f)).toMatchObject({ failing: 0, messages: 0 }); // no "resolved"
    expect(w.shopLooks).toBe(0);
    expect(await statusOf('collected alert of another run')).not.toBe('resolved');
    expect(await statusOf('shop alert of another run')).not.toBe('resolved');
    t += 50 * 60_000;
    expect(await runProdWatch(on, brain, t, f)).toMatchObject({ failing: 0, messages: 2 }); // looked at everything: both resolved
    expect(await statusOf('collected alert of another run')).toBe('resolved');
    expect(await statusOf('shop alert of another run')).toBe('resolved');
  });

  it('every fast host down while the shops were skipped: the failing hosts are named, never "every Ebda host"', async () => {
    const brain = brainStub(env);
    const { w, f } = world();
    await clean();
    let t = Date.now() + 1825 * 86_400_000;
    await runProdWatch(on, brain, t, f);
    w.hostsDown = true;
    w.shopLooks = 0;
    for (let i = 0; i < 2; i++) await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f);
    expect(w.shopLooks).toBe(0);
    expect(w.said.filter((m) => m.includes('every Ebda host'))).toEqual([]);
    expect(w.said.some((m) => m.includes('marketing down'))).toBe(true);
  });

  it('all down, then the hosts recover and the shops do not: the shops are looked at and named in that same run', async () => {
    const brain = brainStub(env);
    const { w, f } = world();
    await clean();
    // the old address is down too, so all configured probes fail
    w.hostsDown = w.shopsDown = true;
    let t = Date.now() + 2190 * 86_400_000;
    await runProdWatch(on, brain, t, f);
    await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f);
    expect(w.said).toHaveLength(1);
    expect(w.said[0]).toContain('every Ebda host'); // all of them were looked at in this run
    w.hostsDown = false;
    expect(await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f)).toMatchObject({ failing: 3 });
    expect(w.said.some((m) => m.includes('demo-store-ar down'))).toBe(true);
    expect(await statusOf('demo-store-ar down')).not.toBe('resolved');
  });

  it('a shop probe that failed is due in every run until it is healthy again, then hourly', async () => {
    const brain = brainStub(env);
    const { w, f } = world();
    await clean();
    const start = Date.now() + 2555 * 86_400_000;
    let t = start;
    await runProdWatch(on, brain, t, f); // healthy look
    w.shopsDown = true; // right after it: the worst case
    while (!w.said.length && t < start + 180 * 60_000) await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f);
    expect((t - start) / 60_000).toBe(70); // the hourly look at 60, the second look 10 min later (120 when it waits an hour)
    w.shopsDown = false;
    w.shopLooks = 0;
    await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f);
    expect(w.shopLooks).toBe(3); // still due: the recovery is seen at once
    await runProdWatch(on, brain, (t += PROD_WATCH_INTERVAL_MS), f);
    expect(w.shopLooks).toBe(3); // healthy again: back to hourly
  });
});
