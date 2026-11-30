import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { admits, checkCronSchedules, checkHeaders, parseCsp, strictCspProblems, thirdPartyProblems } from '../ops/headers-live.mjs';

const policy = JSON.parse(readFileSync(resolve(__dirname, '../ops/headers-live.policy.json'), 'utf8'));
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
    expect(admits(['https://a.x.com/path/'], 'https://a.x.com')).toBe(false);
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
  it('lists every third party the canon names and every class uses only listed ones', () => {
    for (const n of ['posthog', 'meta-pixel', 'sentry', 'cloudflare-insights', 'fonts', 'maps', 'viewer-3d', 'payments']) expect(policy.thirdParties[n], n).toBeTruthy();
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
