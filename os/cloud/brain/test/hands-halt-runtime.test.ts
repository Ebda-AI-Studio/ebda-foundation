import { env, runInDurableObject, SELF } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';
import type { BrainDO } from '../src/brain-do';
import type { Env } from '../src/env';
import type { Finding } from '../src/findings';
import type { HandsProvider } from '../src/hands';

// Gap #7 (rehearsal 3, 2026-12-01): `/fallback on --hands` could not work because wrangler.jsonc hardcodes HANDS_HALT "1" and nothing at run time could lift it.
// The Mac token may now release the Worker-var halt for the Mac's OWN claims for a limited time, and put it back; a stored halt (cost stop) still wins, and
// container starts never see the release.
const T0 = Date.UTC(2026, 11, 1, 12, 0, 0);
const MIN = 60_000;
const HOUR = 60 * MIN;
const rec = (): HandsProvider =>
  ({ name: 'stub', start: async () => ({ externalId: 'x' }), stop: async () => {}, resume: async () => {} }) as unknown as HandsProvider;
async function harness(over: Partial<Env> = {}) {
  const stub = env.BRAIN.get(env.BRAIN.idFromName(crypto.randomUUID()));
  await runInDurableObject(stub, (b: BrainDO) => {
    b.hands = rec();
    b.mappedRepos = new Set(['o/r']);
    const x = b as unknown as { env: Env };
    x.env = { ...x.env, ...over } as Env;
    b.fetchImpl = (async () => new Response('{"ok":true}', { status: 200 })) as typeof fetch;
  });
  return { run: <R>(fn: (b: BrainDO) => R | Promise<R>) => runInDurableObject(stub, (b: BrainDO) => fn(b)) };
}
const docs = (): Finding => ({ source: 'watcher', kind: 'docs', key: crypto.randomUUID(), title: 'fix docs', repo: 'o/r' });
const refused = (r: unknown) => (r as { refused?: string }).refused;

describe('HANDS_HALT runtime release for the Mac (gap #7)', () => {
  it('with HANDS_HALT=1 the Mac claim is refused until the Mac releases the halt, and is refused again after the release lapses', async () => {
    const h = await harness({ HANDS_HALT: '1' });
    await h.run((b) => b.reportUsage({ weeklyUsedPct: 5 }, T0));
    await h.run((b) => b.ingestFinding(docs(), T0));
    expect(refused(await h.run((b) => b.claim('mac-local', 5, T0 + MIN)))).toMatch(/HANDS_HALT is set/);
    await h.run((b) => b.releaseMacHands(60, T0 + 2 * MIN));
    expect(refused(await h.run((b) => b.claim('mac-local', 5, T0 + 3 * MIN))) ?? '').not.toMatch(/HANDS_HALT|halted/); // past the halt gate (a stub provider may still refuse for another reason)
    await h.run((b) => b.ingestFinding(docs(), T0 + 4 * MIN));
    expect(refused(await h.run((b) => b.claim('mac-local', 5, T0 + 3 * HOUR)))).toMatch(/HANDS_HALT is set/);
  });

  it('holdMacHands puts the halt back at once', async () => {
    const h = await harness({ HANDS_HALT: '1' });
    await h.run((b) => b.releaseMacHands(360, T0));
    expect(await h.run((b) => b.macHalted(T0 + MIN))).toBeNull();
    await h.run((b) => b.holdMacHands());
    expect(await h.run((b) => b.macHalted(T0 + 2 * MIN))).toMatch(/HANDS_HALT is set/);
  });

  it('a stored halt (cost stop, manual) still wins over a release', async () => {
    const h = await harness({ HANDS_HALT: '1' });
    await h.run((b) => b.releaseMacHands(360, T0));
    await h.run((b) => b.setHalt('cost stop', T0 + MIN));
    expect(refused(await h.run((b) => b.claim('mac-local', 5, T0 + 2 * MIN)))).toMatch(/halted: cost stop/);
  });

  it('the release is for the Mac only: container starts (and a non-mac provider) stay halted by the var', async () => {
    const h = await harness({ HANDS_HALT: '1' });
    await h.run((b) => b.ingestFinding(docs(), T0));
    await h.run((b) => b.releaseMacHands(360, T0));
    expect(await h.run((b) => b.runNightly(T0 + HOUR))).toMatchObject({ started: false });
    expect(refused(await h.run((b) => b.claim('cloudflare-sandbox', 5, T0 + HOUR)))).toMatch(/HANDS_HALT is set/);
  });

  it('the ttl is clamped: at most 12 h, at least 1 min, garbage means the 6 h default', async () => {
    const h = await harness({ HANDS_HALT: '1' });
    expect((await h.run((b) => b.releaseMacHands(100000, T0))).until).toBe(T0 + 720 * MIN);
    expect((await h.run((b) => b.releaseMacHands(0, T0))).until).toBe(T0 + MIN);
    expect((await h.run((b) => b.releaseMacHands(Number.NaN, T0))).until).toBe(T0 + 360 * MIN);
  });

  it('POST /hands/halt: the Mac token only; a run token, no token or a non-boolean is refused', async () => {
    const call = (auth: string | null, body: unknown) =>
      SELF.fetch('https://brain.test/hands/halt', { method: 'POST', headers: auth ? { Authorization: `Bearer ${auth}` } : {}, body: JSON.stringify(body) });
    expect((await call(null, { halt: false })).status).toBe(401);
    expect((await call('not-the-token', { halt: false })).status).toBe(401);
    expect((await call('test-mac-token', { halt: 'no' })).status).toBe(400);
    const rel = await call('test-mac-token', { halt: false, ttlMin: 30 });
    expect(rel.status).toBe(200);
    const relBody = (await rel.json()) as { halted: string | null; until?: number };
    expect(relBody.halted).toBeNull();
    expect(relBody.until).toBeGreaterThan(Date.now() + 25 * MIN); // the expiry the Mac shows and renews (ttlMin 30)
    expect(relBody.until).toBeLessThanOrEqual(Date.now() + 31 * MIN);
    const hold = await call('test-mac-token', { halt: true });
    expect(hold.status).toBe(200);
  });
});
