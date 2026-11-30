import { describe, it, expect } from 'vitest';
import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
// @ts-expect-error plain .mjs without types
import { extractBrandHosts, parseZones, fetchZones, zoneOf, uncovered, findHardcodedHosts, main } from '../ops/zone-probe.mjs';

const F = 'test/fixtures/zone-probe';
const read = (p: string) => readFileSync(`${F}/${p}`, 'utf8');
const zones = parseZones(read('zones.json'));

describe('zone-probe (canon M09)', () => {
  it('extracts hosts from the domains block only (TS and JSON), strips a suffix dot, ignores social urls', () => {
    expect(extractBrandHosts(read('brand-ok.ts'))).toEqual(['ebda.app', 'api.ebda.app', 'myebda.com']);
    expect(extractBrandHosts(read('brand.json'))).toEqual(['ebda.app', 'chat.ebda.app']);
  });
  it('a brand config without a domains block, or with no hosts, throws (never "no hosts = pass")', () => {
    expect(() => extractBrandHosts('export const X = {}')).toThrow(/no "domains" block/);
    expect(() => extractBrandHosts('domains: { a: 1 }')).toThrow(/no hostnames/);
  });
  it('real brand.ts of this repo yields its hosts', () => {
    const hosts = extractBrandHosts(readFileSync('packages/foundation/src/brand.ts', 'utf8'));
    expect(hosts).toEqual(expect.arrayContaining(['ebda.app', 'store.ebda.app', 'accounts.ebda.app']));
  });
  it('zone matching: equal or subdomain, never a lookalike suffix', () => {
    expect(zoneOf('api.ebda.app', zones)).toBe('ebda.app');
    expect(zoneOf('ebda.app', zones)).toBe('ebda.app');
    expect(zoneOf('notebda.app', zones)).toBeNull();
    expect(zoneOf('ebda.app.evil.com', zones)).toBeNull();
    expect(zoneOf('ebda.store', zones)).toBeNull();
  });
  it('accepts the three zone formats and refuses an empty list', () => {
    expect(parseZones(read('zones-cf.json'))).toEqual(['ebda.app', 'myebda.com']);
    expect(parseZones({ zones: [{ name: 'A.com.' }] })).toEqual(['a.com']);
    expect(() => parseZones(read('zones-empty.json'))).toThrow(/no active zones/);
    expect(() => parseZones('{"x":1}')).toThrow(/expected an array/);
  });
  it('a pending (or moved) zone is NOT owned; active and status-less entries are', () => {
    expect(parseZones({ result: [{ name: 'a.com', status: 'active' }, { name: 'b.com', status: 'pending' }, { name: 'c.com', status: 'moved' }, { name: 'd.com' }] })).toEqual(['a.com', 'd.com']);
    expect(() => parseZones({ result: [{ name: 'b.com', status: 'pending' }] })).toThrow(/no active zones/);
    expect(uncovered(['x.b.com', 'a.com'], parseZones({ result: [{ name: 'a.com', status: 'active' }, { name: 'b.com', status: 'pending' }] }))).toEqual(['x.b.com']);
  });
  it('regression: `subdomains: {` / `xdomains: {` is not read as the `domains` block, and a regex-special key is escaped', () => {
    const only = "export const X = { subdomains: { a: 'evil.example.com' } };";
    expect(() => extractBrandHosts(only)).toThrow(/no "domains" block/);
    expect(extractBrandHosts("{ subdomains: { a: 'evil.example.com' }, domains: { m: 'ebda.app' } }")).toEqual(['ebda.app']);
    expect(() => extractBrandHosts("domains: { m: 'ebda.app' }", '(.*')).not.toThrow(/Invalid regular expression/);
  });
  it('flags every brand host whose zone is missing', () => {
    expect(uncovered(extractBrandHosts(read('brand-bad.ts')), zones)).toEqual(['ebda.store', 'ebdaaistudio.org']);
    expect(uncovered(extractBrandHosts(read('brand-ok.ts')), zones)).toEqual([]);
  });
  it('hardcoded-host grep: flags literals outside the brand config, tests and docs', () => {
    const files = [
      { path: 'src/leaky.ts', text: read('src/leaky.ts') },
      { path: 'src/clean.ts', text: read('src/clean.ts') },
      { path: 'src/brand.ts', text: read('src/brand.ts') },
      { path: 'src/__tests__/ok.ts', text: read('src/__tests__/ok.ts') },
      { path: 'docs/x.md', text: 'see https://help.ebda.app' },
    ];
    const hits = findHardcodedHosts(files, ['ebda.app', 'myebda.com']);
    expect(hits.map((h: string) => h.split(': ')[0])).toEqual(['src/leaky.ts:1', 'src/leaky.ts:2']);
    expect(findHardcodedHosts(files, ['ebda.app', 'myebda.com'], ['src/leaky.ts'])).toEqual([]);
    expect(findHardcodedHosts([{ path: 'a.ts', text: 'x notebda.app y' }], ['ebda.app'])).toEqual([]);
  });
  it('fetchZones paginates with a stub fetch and never needs a live token', async () => {
    const pages = [
      { success: true, result: [{ name: 'a.com' }], result_info: { total_pages: 2 } },
      { success: true, result: [{ name: 'b.com' }], result_info: { total_pages: 2 } },
    ];
    let n = 0; const seen: string[] = [];
    const f = async (u: string, o: any) => { seen.push(o.headers.Authorization); return { ok: true, json: async () => pages[n++] }; };
    expect(await fetchZones('T', f)).toEqual(['a.com', 'b.com']);
    expect(seen).toEqual(['Bearer T', 'Bearer T']);
    await expect(fetchZones('T', async () => ({ ok: false, status: 403, json: async () => ({}) }))).rejects.toThrow(/HTTP 403/);
    await expect(fetchZones('T', async () => ({ ok: true, json: async () => ({ success: false, errors: [{ message: 'bad token' }] }) }))).rejects.toThrow(/bad token/);
  });
  it('the LIVE path honours status: a pending and a moved zone from the API are not owned', async () => {
    const page = { success: true, result: [{ name: 'ebda.app', status: 'active' }, { name: 'pend.com', status: 'pending' }, { name: 'moved.com', status: 'moved' }], result_info: { total_pages: 1 } };
    const f = async () => ({ ok: true, json: async () => page });
    expect(await fetchZones('T', f)).toEqual(['ebda.app']);
    const brand = `${F}/brand-live-pending.ts`;
    expect(await main(['--brand', brand, '--cf-token-env', 'TOK'], { TOK: 'x' }, f)).toBe(1);
    await expect(fetchZones('T', async () => ({ ok: true, json: async () => ({ success: true, result: [{ name: 'pend.com', status: 'pending' }], result_info: { total_pages: 1 } }) }))).rejects.toThrow(/no active zones/);
  });
  it('CLI exit codes: 0 covered, 1 uncovered or hard-coded host, 2 unusable input', () => {
    const run = (...a: string[]) => spawnSync('node', ['ops/zone-probe.mjs', ...a], { encoding: 'utf8', env: { ...process.env, CF_TOKEN_FIXTURE: '' } });
    expect(run('--brand', `${F}/brand-ok.ts`, '--zones', `${F}/zones.json`).status).toBe(0);
    const bad = run('--brand', `${F}/brand-bad.ts`, '--zones', `${F}/zones.json`);
    expect(bad.status).toBe(1);
    expect(bad.stderr).toMatch(/"ebda\.store"/);
    expect(run('--brand', `${F}/brand-ok.ts`, '--zones', `${F}/zones-empty.json`).status).toBe(2);
    expect(run('--brand', `${F}/missing.ts`, '--zones', `${F}/zones.json`).status).toBe(2);
    expect(run('--brand', `${F}/brand-ok.ts`).status).toBe(2);
    expect(run('--brand', `${F}/brand-ok.ts`, '--cf-token-env', 'CF_TOKEN_FIXTURE').status).toBe(2);
    const leak = run('--brand', `${F}/brand-ok.ts`, '--zones', `${F}/zones.json`, '--grep', `${F}/src`);
    expect(leak.status).toBe(1);
    expect(leak.stderr).toMatch(/leaky\.ts:1: hard-coded host "help\.ebda\.app"/);
    expect(leak.stderr).not.toMatch(/clean\.ts|brand\.ts|__tests__/);
  });
  it('main() with a stub fetch runs the CF path end to end', async () => {
    const f = async () => ({ ok: true, json: async () => ({ success: true, result: [{ name: 'ebda.app' }, { name: 'myebda.com' }], result_info: { total_pages: 1 } }) });
    expect(await main(['--brand', `${F}/brand-ok.ts`, '--cf-token-env', 'TOK'], { TOK: 'x' }, f)).toBe(0);
    expect(await main(['--brand', `${F}/brand-bad.ts`, '--cf-token-env', 'TOK'], { TOK: 'x' }, f)).toBe(1);
  });
});
