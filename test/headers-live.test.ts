import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { admits, checkCronSchedules, checkHeaders, externalSourceProblems, isFirstPartySource, parseCsp, strictCspProblems, thirdPartyProblems } from '../ops/headers-live.mjs';

const policyBytes = readFileSync(resolve(__dirname, '../ops/headers-live.policy.json'));
const policy = JSON.parse(policyBytes.toString('utf8'));
const ALL = (cls: string) => policy.classes[cls].uses as string[];

/** A CSP that admits every listed third party of a class (built from the policy file's first alternative per need) and is strict. */
function goodCsp(uses: string[]): string {
  const dirs: Record<string, Set<string>> = { 'default-src': new Set(["'self'"]), 'script-src': new Set(["'self'", "'nonce-abc'"]), 'object-src': new Set(["'none'"]), 'base-uri': new Set(["'self'"]), 'frame-ancestors': new Set(["'none'"]) };
  for (const u of uses) for (const n of policy.thirdParties[u].needs) { (dirs[n.directive] ??= new Set(["'self'"])).add(n.anyOf[0]); }
  return Object.entries(dirs).map(([d, s]) => `${d} ${[...s].join(' ')}`).join('; ');
}
const HSTS = 'max-age=31536000; includeSubDomains';
const hdrs = (over: Record<string, string | undefined> = {}, cls = 'admin') => {
  const base: Record<string, string> = { 'content-security-policy': goodCsp(ALL(cls)), 'strict-transport-security': HSTS, 'x-content-type-options': 'nosniff', 'referrer-policy': 'strict-origin-when-cross-origin' };
  for (const [k, v] of Object.entries(over)) { if (v === undefined) delete base[k]; else base[k] = v; }
  return base;
};
const stub = (map: Record<string, { status?: number; headers: Record<string, string> }>) => async (url: string) => {
  const r = map[url];
  if (!r) throw new Error('no route');
  return new Response('', { status: r.status ?? 200, headers: r.headers });
};
const run = (cls: string, headers: Record<string, string>, extra: Record<string, { status?: number; headers: Record<string, string> }> = {}) =>
  checkHeaders({ targets: [{ cls, url: 'https://h.test/' }], policy, fetchImpl: stub({ 'https://h.test/': { headers }, ...extra }) });
const failed = (r: Array<{ ok: boolean; name: string; detail: string }>) => r.filter((x) => !x.ok).map((x) => x.name);

describe('headers-live per host class', () => {
  it('every host class passes with a strict CSP that admits its listed third parties', async () => {
    for (const cls of ['slug-host', 'custom-domain', 'myebda', 'admin', 'accounts']) expect(failed(await run(cls, hdrs({ 'content-security-policy': goodCsp(ALL(cls)) }, cls))), cls).toEqual([]);
  });
  it('missing CSP, report-only on a normal class, and report-only on an embed class', async () => {
    expect(failed(await run('admin', hdrs({ 'content-security-policy': undefined })))).toContain('strict CSP');
    const ro = hdrs({ 'content-security-policy': undefined, 'content-security-policy-report-only': goodCsp(ALL('admin')) });
    expect(failed(await run('admin', ro))).toContain('strict CSP');
    expect(failed(await run('embed', { ...ro, 'content-security-policy-report-only': "default-src 'self'" }))).toEqual([]);
  });
  describe('Store API', () => {
    // The API serves JSON; default-src 'none' also denies objects without an explicit object-src.
    const csp = "default-src 'none'; frame-ancestors 'none'; base-uri 'self'; form-action 'self'";
    const apiHeaders = (over: Record<string, string | undefined> = {}) =>
      hdrs({ 'content-security-policy': csp, 'strict-transport-security': `${HSTS}; preload`, ...over }, 'api');

    it('accepts the security headers served by the Store API health endpoint', async () => {
      expect(policy.classes.api).toMatchObject({ firstPartyOnly: true, uses: [] });
      expect(failed(await run('api', apiHeaders()))).toEqual([]);
    });

    it.each([
      ['report-only CSP', { 'content-security-policy': undefined, 'content-security-policy-report-only': csp }, 'strict CSP'],
      ['frameable response', { 'content-security-policy': csp.replace("frame-ancestors 'none'", "frame-ancestors 'self'") }, 'frame-ancestors'],
      ['third-party connection', { 'content-security-policy': `${csp}; connect-src https://us.i.posthog.com` }, 'third parties not blocked'],
      ['short HSTS', { 'strict-transport-security': 'max-age=300; includeSubDomains' }, 'HSTS'],
      ['HSTS without subdomains', { 'strict-transport-security': 'max-age=31536000' }, 'HSTS'],
      ['missing nosniff', { 'x-content-type-options': undefined }, 'x-content-type-options'],
      ['missing referrer policy', { 'referrer-policy': undefined }, 'referrer-policy'],
    ] as const)('rejects %s', async (_case, overrides, check) => {
      expect(failed(await run('api', apiHeaders(overrides)))).toEqual([check]);
    });
  });
  it('strictness: unsafe-eval, unsafe-inline without nonce, wildcard, https: in script-src, no object-src none', () => {
    const ok = "default-src 'self'; script-src 'self' 'nonce-x'; object-src 'none'; base-uri 'self'; frame-ancestors 'none'";
    expect(strictCspProblems(parseCsp(ok))).toEqual([]);
    expect(strictCspProblems(parseCsp(ok.replace("'nonce-x'", "'unsafe-eval'")))[0]).toMatch(/unsafe-eval/);
    expect(strictCspProblems(parseCsp(ok.replace("'nonce-x'", "'unsafe-inline'")))[0]).toMatch(/unsafe-inline/);
    expect(strictCspProblems(parseCsp(ok.replace("'nonce-x'", "'unsafe-inline' 'nonce-x'")))).toEqual([]);
    expect(strictCspProblems(parseCsp(ok.replace("'nonce-x'", '*')))[0]).toMatch(/allows \*/);
    expect(strictCspProblems(parseCsp(ok.replace("'nonce-x'", 'https:')))[0]).toMatch(/https:/);
    expect(strictCspProblems(parseCsp(ok.replace("object-src 'none'; ", '')))[0]).toMatch(/object-src/);
    expect(strictCspProblems(parseCsp(ok.replace('; frame-ancestors \'none\'', '')))[0]).toMatch(/frame-ancestors/);
  });
  it('a strict CSP that blocks a listed third party fails, naming it (each listed party)', async () => {
    // fonts accepts 'self' (Ebda self-hosts Plex), so removing it from the CSP rightly does not block; covered by the next test
    for (const cls of ['slug-host']) for (const u of ALL(cls).filter((x: string) => x !== 'fonts')) {
      const csp = goodCsp(ALL(cls).filter((x: string) => x !== u));
      const r = await run(cls, hdrs({ 'content-security-policy': csp }, cls));
      const bad = r.find((x: { name: string }) => x.name === 'third parties not blocked');
      expect(bad?.ok, u).toBe(false);
      expect(bad?.detail, u).toContain(`${u}:`);
    }
  });
  it("self-hosted fonts are admitted by 'self'; Google Fonts need their origins when the page uses them", () => {
    expect(thirdPartyProblems([parseCsp("default-src 'self'")], ['fonts'], policy.thirdParties)).toEqual([]);
    expect(thirdPartyProblems([parseCsp("default-src 'none'; font-src https://fonts.gstatic.com; style-src https://fonts.googleapis.com")], ['fonts'], policy.thirdParties)).toEqual([]);
    expect(thirdPartyProblems([parseCsp("default-src 'none'")], ['fonts'], policy.thirdParties)).toHaveLength(2);
  });
  it('default-src fallback blocks too, and a wildcard host admits the origin', () => {
    expect(thirdPartyProblems([parseCsp("default-src 'self'")], ['posthog'], policy.thirdParties)).toHaveLength(2);
    expect(thirdPartyProblems([parseCsp("default-src 'self' https://*.posthog.com")], ['posthog'], policy.thirdParties)).toEqual([]);
    expect(thirdPartyProblems([parseCsp("script-src 'self' https://*.i.posthog.com; connect-src https://*.i.posthog.com")], ['posthog'], policy.thirdParties)).toEqual([]);
  });
  it('every policy in a multi-policy header must admit the third party', async () => {
    const a = goodCsp(ALL('admin'));
    const b = goodCsp(ALL('admin').filter((x: string) => x !== 'sentry'));
    expect(failed(await run('admin', hdrs({ 'content-security-policy': `${a}, ${b}` })))).toContain('third parties not blocked');
  });
  it('source matching', () => {
    expect(admits(["'self'"], "'self'")).toBe(true);
    expect(admits(['https://*.x.com'], 'https://a.x.com')).toBe(true);
    expect(admits(['https://*.x.com'], 'https://x.com')).toBe(false);
    expect(admits(['https:'], 'https://a.x.com')).toBe(true);
    expect(admits(['blob:'], 'blob:')).toBe(true);
    expect(admits(["'none'"], 'https://a.x.com')).toBe(false);
    expect(admits(['https://a.x.com/path/'], 'https://a.x.com')).toBe(true); // a path-restricted source counts as its origin
    expect(admits(undefined, 'https://a.x.com')).toBe(true);
  });
  it('frame-ancestors outside the class allowlist fails', async () => {
    const csp = goodCsp(ALL('admin')).replace("frame-ancestors 'none'", 'frame-ancestors https://evil.test');
    expect(failed(await run('admin', hdrs({ 'content-security-policy': csp })))).toContain('frame-ancestors');
  });
  it('HSTS: missing, short, and missing includeSubDomains where the class needs it', async () => {
    expect(failed(await run('admin', hdrs({ 'strict-transport-security': undefined })))).toEqual(['HSTS']);
    expect(failed(await run('admin', hdrs({ 'strict-transport-security': 'max-age=300; includeSubDomains' })))).toEqual(['HSTS']);
    expect(failed(await run('admin', hdrs({ 'strict-transport-security': 'max-age=31536000' })))).toEqual(['HSTS']);
    expect(failed(await run('slug-host', hdrs({ 'strict-transport-security': 'max-age=31536000', 'content-security-policy': goodCsp(ALL('slug-host')) }, 'slug-host')))).toEqual([]);
  });
  it('required headers and unknown class and 5xx and unreachable', async () => {
    expect(failed(await run('admin', hdrs({ 'x-content-type-options': undefined })))).toEqual(['x-content-type-options']);
    expect(failed(await run('nope', hdrs()))).toEqual(['host class']);
    expect(failed(await checkHeaders({ targets: [{ cls: 'admin', url: 'https://h.test/' }], policy, fetchImpl: stub({ 'https://h.test/': { status: 503, headers: hdrs() } }) }))).toContain('status');
    expect(failed(await checkHeaders({ targets: [{ cls: 'admin', url: 'https://gone.test/' }], policy, fetchImpl: stub({}) }))).toEqual(['reachable']);
  });
  it('follows redirects and judges the final response', async () => {
    const r = await checkHeaders({ targets: [{ cls: 'admin', url: 'https://a.test/' }], policy, fetchImpl: stub({ 'https://a.test/': { status: 301, headers: { location: 'https://b.test/x' } }, 'https://b.test/x': { headers: hdrs({ 'strict-transport-security': undefined }) } }) });
    expect(failed(r)).toEqual(['HSTS']);
  });
});

describe('policy file', () => {
  it('pins the exact policy bytes that foundation sync copies to consumer locks', () => {
    expect(createHash('sha256').update(policyBytes).digest('hex')).toBe('4cf560b80375b9be263f50e1428282e619e03b5e5fe9de079f09650804a2412b');
  });
  it('lists every third party the canon names and every class uses only listed ones', () => {
    for (const n of ['posthog', 'meta-pixel', 'sentry', 'cloudflare-insights', 'fonts', 'maps', 'viewer-3d', 'payments-embed']) expect(policy.thirdParties[n], n).toBeTruthy();
    for (const c of Object.values(policy.classes) as Array<{ uses: string[] }>) for (const u of c.uses) expect(policy.thirdParties[u], u).toBeTruthy();
    for (const c of ['slug-host', 'custom-domain', 'myebda', 'admin', 'accounts']) expect(policy.classes[c].csp).toBe('enforced');
  });
});

describe('cron schedule list (weekday 1 = SUNDAY, 0 rejected)', () => {
  it('accepts a named-weekday list in API shape and string shape', () => {
    expect(checkCronSchedules(['*/5 * * * *', '0 5 * * MON'])).toEqual([]);
    expect(checkCronSchedules({ result: { schedules: [{ cron: '0 9 * * MON-FRI' }] } })).toEqual([]);
  });
  it('flags numeric weekdays, empty list, duplicates and drift from the config', () => {
    expect(checkCronSchedules(['0 9 * * 0'])[0]).toMatch(/0 is rejected/);
    expect(checkCronSchedules(['0 9 * * 1'])[0]).toMatch(/1 means Sunday/);
    expect(checkCronSchedules([])[0]).toMatch(/no live schedules/);
    expect(checkCronSchedules(['* * * * *', '* * * * *'])).toContain('duplicate live schedules');
    expect(checkCronSchedules(['*/5 * * * *'], ['*/5 * * * *', '0 3 * * SUN'])).toEqual(['expected cron not live: "0 3 * * SUN"']);
    expect(checkCronSchedules(['*/5 * * * *', '0 1 * * *'], ['*/5 * * * *'])).toEqual(['live cron not in config: "0 1 * * *"']);
    expect(checkCronSchedules([], [])).toEqual([]);
  });
});

describe('review round: real third parties must not fail', () => {
  const tp = policy.thirdParties;
  it('a concrete host satisfies a wildcard need (Sentry ingest host, OSM tile host)', () => {
    expect(thirdPartyProblems([parseCsp("default-src 'self'; connect-src 'self' https://o4501.ingest.sentry.io")], ['sentry'], tp)).toEqual([]);
    expect(thirdPartyProblems([parseCsp("default-src 'none'; img-src https://a.tile.openstreetmap.org; frame-src https://www.openstreetmap.org")], ['maps'], tp)).toEqual([]);
    expect(thirdPartyProblems([parseCsp("default-src 'none'; connect-src https://evil.example")], ['sentry'], tp)).toHaveLength(1);
    expect(admits(['https://notsentry.io'], 'https://*.sentry.io')).toBe(false);
  });
  it('payments-embed: a page that embeds ONE gateway frame passes, one with none fails', () => {
    for (const host of ['https://accept.paymob.com', 'https://checkout.kashier.io', 'https://www.atfawry.com'])
      expect(thirdPartyProblems([parseCsp(`default-src 'self'; frame-src ${host}; form-action 'self' ${host}`)], ['payments-embed'], tp), host).toEqual([]);
    expect(thirdPartyProblems([parseCsp("default-src 'self'; frame-src 'self'")], ['payments-embed'], tp)[0]).toMatch(/payments-embed: frame-src blocks/);
  });
  it('no storefront class claims a payment frame (the Store checkout redirects top-level): the live ameliaaurum CSP, frame-src without any gateway, passes', async () => {
    for (const cls of ['slug-host', 'custom-domain', 'myebda']) expect(policy.classes[cls].uses, cls).not.toContain('payments-embed');
    const live = "default-src 'self'; base-uri 'self'; object-src 'none'; form-action 'self'; script-src 'self' 'nonce-LIVE' 'strict-dynamic' 'wasm-unsafe-eval' https://www.googletagmanager.com https://www.googleadservices.com https://googleads.g.doubleclick.net https://connect.facebook.net https://analytics.tiktok.com https://sc-static.net https://static.ads-twitter.com https://s.pinimg.com https://cdn.onesignal.com https://*.onesignal.com https://eu-assets.i.posthog.com https://eu.i.posthog.com https://static.cloudflareinsights.com; script-src-attr 'none'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com https://cdn.onesignal.com https://onesignal.com https://*.onesignal.com; font-src 'self' https://fonts.gstatic.com data:; img-src 'self' data: https: blob:; media-src 'self' https://*.r2.dev https://media.ebda.app blob:; connect-src 'self' blob: https://api.ebda.app https://media.ebda.app https://*.google-analytics.com https://www.googleadservices.com https://googleads.g.doubleclick.net https://www.google.com https://www.facebook.com https://connect.facebook.net https://analytics.tiktok.com wss://api.ebda.app https://fonts.googleapis.com https://fonts.gstatic.com https://*.onesignal.com wss://*.onesignal.com https://ebda.app https://eu.i.posthog.com https://eu-assets.i.posthog.com https://*.ingest.de.sentry.io https://*.ingest.us.sentry.io https://*.ingest.sentry.io https://cloudflareinsights.com; worker-src 'self' blob:; frame-src https://www.facebook.com https://td.doubleclick.net https://www.google.com https://maps.google.com https://google.com; frame-ancestors 'self' https://store.ebda.app"; // GET https://ameliaaurum.ebda.app/ after redirects, 2026-11-30 (nonce replaced)
    expect(failed(await run('slug-host', hdrs({ 'content-security-policy': live }, 'slug-host')))).not.toContain('third parties not blocked');
  });
  it('accounts is firstPartyOnly: the live accounts CSP passes, an external script or connect host in it fails', async () => {
    expect(policy.classes.accounts.firstPartyOnly).toBe(true);
    expect(policy.classes.accounts.uses).toEqual([]);
    const live = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src https://ebda.app; form-action 'none'; base-uri 'none'; frame-ancestors 'none'";
    const ok = await run('accounts', hdrs({ 'content-security-policy': live }, 'accounts'));
    expect(failed(ok)).toEqual([]);
    expect(ok.find((x: { name: string }) => x.name === 'third parties not blocked')!.detail).toMatch(/first-party only/);
    const bad = await run('accounts', hdrs({ 'content-security-policy': live.replace("connect-src 'self'", "connect-src 'self' https://us.i.posthog.com").replace("script-src 'self'", "script-src 'self' https://evil.example") }, 'accounts'));
    expect(failed(bad)).toContain('third parties not blocked');
    expect(bad.find((x: { name: string }) => x.name === 'third parties not blocked')!.detail).toMatch(/script-src: https:\/\/evil\.example/);
    expect(externalSourceProblems([parseCsp("default-src 'none'; img-src https://ebda.app; script-src 'self'")])).toEqual([]);
  });
  describe('firstPartyOnly resolves every directive through its fallback and checks all third-party-bearing ones', () => {
    const ext = (csp: string) => externalSourceProblems([parseCsp(csp)]);
    const BASE = "object-src 'none'; base-uri 'none'; frame-ancestors 'none'";
    it('the live accounts CSP is clean (first-party ebda.app hosts, the accounts host itself included)', () => {
      expect(ext(`default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src https://ebda.app; form-action 'none'; ${BASE}`)).toEqual([]);
      expect(ext(`default-src 'self'; img-src https://ebda.app https://accounts.ebda.app data: blob:; ${BASE}`)).toEqual([]);
    });
    it('(1) an external default-src is caught under every directive that falls back to it', () => {
      for (const d of ['https://cdn.x.com', '*', "'self' https://*.ebda.app", 'https:'])
        expect(ext(`default-src ${d}; ${BASE}`).join('|'), d).toMatch(/script-src-elem|connect-src/);
      const r = ext(`default-src https://cdn.x.com; ${BASE}`).join('|');
      for (const dir of ['script-src', 'connect-src', 'font-src', 'frame-src', 'img-src', 'style-src', 'worker-src', 'manifest-src', 'child-src']) expect(r, dir).toContain(`in ${dir}:`);
      expect(ext("default-src 'none'; script-src 'self'")).toEqual([]);
    });
    it('(2) bare wss:/ws:, localhost:3000, an IP and a bare scheme in connect-src fail', () => {
      for (const src of ['wss:', 'ws:', 'localhost:3000', 'http://localhost:3000', '127.0.0.1:8787', 'https:'])
        expect(ext(`default-src 'none'; connect-src 'self' ${src}`).join('|'), src).toContain('in connect-src:');
    });
    it('(3) img-src, style-src, worker-src, manifest-src and form-action are checked', () => {
      for (const d of ['img-src', 'style-src', 'worker-src', 'manifest-src', 'form-action'])
        expect(ext(`default-src 'none'; ${d} 'self' https://evil.example`).join('|'), d).toContain(`in ${d}: https://evil.example`);
    });
    it('(3) first-party: explicit ebda.app hosts, never a wildcard or a lookalike', () => {
      for (const ok of ['https://ebda.app', 'https://accounts.ebda.app', "'self'", 'data:', "'nonce-abc'", "'strict-dynamic'"]) expect(isFirstPartySource(ok), ok).toBe(true);
      for (const bad of ['https://*.ebda.app', '*', 'https:', 'wss:', 'https://ebda.app.evil.com', 'https://notebda.app', 'https://a.b.ebda.app.evil.io', 'localhost:3000']) expect(isFirstPartySource(bad), bad).toBe(false);
    });
    it('(4) frame-src and child-src each have their own negative case', () => {
      expect(ext("default-src 'none'; frame-src https://www.youtube.com").join('|')).toContain('in frame-src: https://www.youtube.com');
      expect(ext("default-src 'none'; child-src https://www.youtube.com").join('|')).toContain('in child-src: https://www.youtube.com');
    });
  });
  it('a path-restricted Meta Pixel source (https://www.facebook.com/tr) counts as the origin', () => {
    expect(thirdPartyProblems([parseCsp("default-src 'none'; script-src https://connect.facebook.net; connect-src https://www.facebook.com/tr https://connect.facebook.net; img-src https://www.facebook.com/tr")], ['meta-pixel'], tp)).toEqual([]);
  });
  it("CSP3 fallback pattern is strict; strict-dynamic needs a nonce/hash; plain https: / unsafe-inline without trust still fail", () => {
    const base = "object-src 'none'; base-uri 'none'; frame-ancestors 'none'";
    expect(strictCspProblems(parseCsp(`script-src 'nonce-a' 'strict-dynamic' https: 'unsafe-inline'; ${base}`))).toEqual([]);
    expect(strictCspProblems(parseCsp(`script-src 'strict-dynamic' https:; ${base}`))[0]).toMatch(/strict-dynamic.*no nonce/);
    expect(strictCspProblems(parseCsp(`script-src https: 'unsafe-inline'; ${base}`)).length).toBeGreaterThan(0);
  });
  it("with 'strict-dynamic' + nonce a script need is met by the nonce, hosts beside it do not count; without a nonce it is not met", () => {
    const withNonce = parseCsp("script-src 'nonce-a' 'strict-dynamic'; connect-src https://us.i.posthog.com");
    expect(thirdPartyProblems([withNonce], ['posthog'], tp)).toEqual([]);
    // host listed beside strict-dynamic WITHOUT a nonce is ignored by browsers: the script need fails
    const noNonce = parseCsp("script-src 'strict-dynamic' https://us-assets.i.posthog.com; connect-src https://us.i.posthog.com");
    expect(thirdPartyProblems([noNonce], ['posthog'], tp)[0]).toMatch(/posthog: script-src blocks/);
  });
  it('frame-ancestors is per class: the storefront classes admit the builder origin (store.ebda.app), admin does not', async () => {
    const csp = (cls: string) => goodCsp(ALL(cls)).replace("frame-ancestors 'none'", 'frame-ancestors https://store.ebda.app');
    expect(failed(await run('slug-host', hdrs({ 'content-security-policy': csp('slug-host') }, 'slug-host')))).toEqual([]);
    expect(failed(await run('admin', hdrs({ 'content-security-policy': csp('admin') })))).toContain('frame-ancestors');
  });
  it('a host class that declares no third parties is an error (it would silently pass)', async () => {
    const p = { ...policy, classes: { ...policy.classes, bare: { csp: 'enforced', hsts: { minAge: 31536000 }, frameAncestorsAllow: ["'none'"], uses: [] }, missing: { csp: 'enforced', hsts: { minAge: 31536000 }, frameAncestorsAllow: ["'none'"] } } };
    for (const cls of ['bare', 'missing']) {
      const r = await checkHeaders({ targets: [{ cls, url: 'https://h.test/' }], policy: p, fetchImpl: stub({ 'https://h.test/': { headers: hdrs() } }) });
      expect(failed(r), cls).toContain('third parties not blocked');
      expect(r.find((x: { name: string }) => x.name === 'third parties not blocked')?.detail).toMatch(/declares no third parties/);
    }
  });
});

describe('review round 3: script-src-elem / script-src-attr and TLD wildcards', () => {
  const base = "object-src 'none'; base-uri 'none'; frame-ancestors 'none'";
  it('script-src-elem and script-src-attr are held to the same rules', () => {
    expect(strictCspProblems(parseCsp(`script-src 'nonce-a'; script-src-elem 'nonce-a'; script-src-attr 'none'; ${base}`))).toEqual([]);
    expect(strictCspProblems(parseCsp(`script-src 'nonce-a'; script-src-elem 'unsafe-eval' 'self'; ${base}`))[0]).toMatch(/script-src-elem has 'unsafe-eval'/);
    expect(strictCspProblems(parseCsp(`script-src 'nonce-a'; script-src-attr 'unsafe-inline'; ${base}`))[0]).toMatch(/script-src-attr has 'unsafe-inline'/);
    expect(strictCspProblems(parseCsp(`script-src 'self'; script-src-elem https:; ${base}`))[0]).toMatch(/script-src-elem allows https:/);
  });
  it('a script need is judged on script-src-elem when present', () => {
    const tp = policy.thirdParties;
    expect(thirdPartyProblems([parseCsp("script-src 'self' https://us-assets.i.posthog.com; script-src-elem 'self'; connect-src https://us.i.posthog.com")], ['posthog'], tp)[0]).toMatch(/posthog: script-src blocks/);
    expect(thirdPartyProblems([parseCsp("script-src 'self'; script-src-elem 'self' https://us-assets.i.posthog.com; connect-src https://us.i.posthog.com")], ['posthog'], tp)).toEqual([]);
  });
  it('TLD-style wildcard sources are rejected in script directives', () => {
    for (const w of ['https://*.com', '*.io', 'https://*.co.uk', '*.com.eg']) expect(strictCspProblems(parseCsp(`script-src 'self' ${w}; ${base}`))[0], w).toMatch(/TLD wildcard/);
    expect(strictCspProblems(parseCsp(`script-src 'self' https://*.posthog.com; ${base}`))).toEqual([]);
  });
});
