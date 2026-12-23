import { describe, it, expect } from 'vitest';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
// @ts-expect-error plain .mjs without types
import { SAMPLES, URL_RULES, attach, buildSql, checkOffline, cleanRecord, cleanUrl, detach, main, preview, withoutNulls } from '../ops/logpush-clean.mjs';
// @ts-expect-error plain .mjs without types
import { aggregate, evaluateLogAlerts, eventKind } from '../os/ops/lib/ebda-logs-core.mjs';

// Made-up records only. What Cloudflare's own SQL engine answers is proven by `--clean=preview`, not here: these tests prove the rules, the
// alerts on rewritten records, and that nothing is attached unless it is named and the preview agreed.
type Rec = Record<string, any>;
const SH = readFileSync('ops/logpush-setup.sh', 'utf8');
const listIn = (name: string): string[] => JSON.parse(new RegExp(`^${name}='(.*)'$`, 'm').exec(SH)?.[1] ?? 'null');
const WORKERS = listIn('WORKERS');
const FIELDS = listIn('FIELDS');
const clean = (r: Rec): Rec => cleanRecord(r, WORKERS);
const sample = (n: string): Rec => (SAMPLES as Record<string, Rec>)[n]!;

describe('what is stored after the rewriting step', () => {
  it('no header, query string or code of any sample is left, and the samples do hold them before', () => {
    expect(JSON.stringify(SAMPLES)).toContain('MADEUP');
    for (const n of Object.keys(SAMPLES)) expect(JSON.stringify(clean(sample(n))), n).not.toContain('MADEUP');
    expect(checkOffline(WORKERS)).toEqual([]);
  });
  it('a request keeps exactly method, address, status and ray id', () => {
    expect(withoutNulls(clean(sample('shop5xx')).Event)).toEqual({ Request: { URL: 'https://shop.example/products/linen-shirt', Method: 'GET' }, Response: { Status: 500 }, RayID: 'ray1' });
    expect(clean(sample('shop5xx')).Exceptions).toEqual(sample('shop5xx').Exceptions);
  });
  it('codes in a path are masked, in any letter case; ids, slugs and host names stay readable', () => {
    expect(cleanUrl('https://s.example/o/abc?x=1')).toBe('https://s.example/o/:code');
    expect(cleanUrl('https://s.example/api/v1/public/ORDER-STATUS/abc')).toBe('https://s.example/api/v1/public/order-status/:code');
    expect(cleanUrl('https://s.example/api/v1/webhooks/shipping/bosta/store-1/abc')).toBe('https://s.example/api/v1/webhooks/shipping/bosta/:code');
    expect(cleanUrl('https://s.example/instapay-proof/abc')).toBe('https://s.example/instapay-proof/:code');
    expect(cleanUrl(sample('unknownLongCode').Event.Request.URL)).toBe('https://api.example/new-thing/:long/x');
    for (const same of ['https://api.example/stores/0b9b8f8e-1111-4222-8333-444455556666/layout', 'https://averyverylongshopnamewithoutanydashatallinit.shops.example/cart', 'https://s.example/products/oversized-linen-shirt', 'https://s.example/'])
      expect(cleanUrl(same)).toBe(same);
  });
  it('a record it does not know is stored without event detail, never dropped and never passed through', () => {
    for (const n of ['unknownEvent', 'email', 'noEvent']) {
      expect(withoutNulls(clean(sample(n)).Event), n).toEqual({});
      expect(clean(sample(n)).ScriptName, n).toBe('ebda-api');
    }
    for (const Event of [undefined, 'text', 7, [], { Request: 'text' }, { Request: { URL: 5 } }, { Response: { Status: 'x' } }]) expect(() => clean({ ScriptName: 'ebda-api', Event })).not.toThrow();
  });
  it('a Worker the job does not ship is not stored', () => {
    expect(clean(sample('otherWorker'))).toBeNull();
  });
});

describe('the reader and the alerts on rewritten records', () => {
  const many = (n: number, name: string) => Array.from({ length: n }, () => clean(sample(name)));
  const beat = [clean(sample('cron')), clean({ ...sample('cron'), ScriptName: 'ebda-api' })];
  const alert = (recs: Rec[], key: string) => evaluateLogAlerts(recs, recs).find((a: Rec) => a.key === key);

  it('the shop 5xx alert fires and names the page', () => {
    const a = alert([...beat, ...many(10, 'shop5xx'), ...many(40, 'longHost')], 'storefront-5xx');
    expect(a?.severity).toBe('P1');
    expect(a?.detail).toContain('shop.example/products/linen-shirt');
  });
  it('the API 429 alert fires and names the route', () => {
    const a = alert([...beat, ...many(25, 'api429')], 'api-429');
    expect(a?.severity).toBe('P1');
    expect(a?.detail).toContain('/public/store/resolve');
  });
  it('healthy traffic raises neither', () => {
    const recs = [...beat, ...many(50, 'longHost'), ...many(50, 'uuidPath')];
    expect(evaluateLogAlerts(recs, recs)).toEqual([]);
  });
  it('every kind of record keeps its kind, whether absent keys are left out or written as null', () => {
    const kinds = { shop5xx: 'fetch', noAnswer: 'fetch', rpc: 'rpc', cron: 'scheduled', queue: 'queue', unknownEvent: 'other' };
    for (const [n, kind] of Object.entries(kinds)) {
      expect(eventKind(clean(sample(n))), `${n} with nulls`).toBe(kind);
      expect(eventKind(withoutNulls(clean(sample(n)))), `${n} without nulls`).toBe(kind);
    }
    expect(aggregate([clean(sample('noAnswer'))]).errPaths).toEqual([['none|ebda-web|shop.example/', 1]]);
  });
});

describe('the SQL', () => {
  const sql: string = buildSql(WORKERS);
  it('never selects the event whole, or its headers, and names every field the job ships', () => {
    expect(sql).not.toMatch(/Headers|\bCF\b/);
    // every use of Event reads one named key of it (or names the rebuilt column)
    expect(sql.replace(/AS Event\b/, '').match(/\bEvent\b(?! ->)/g)).toBeNull();
    for (const f of FIELDS) expect(sql, f).toContain(f);
  });
  it('holds the job filter and every address rule, in order', () => {
    for (const w of WORKERS) expect(sql).toContain(`'${w}'`);
    let at = 0;
    for (const [re, to, flags] of URL_RULES) {
      at = sql.indexOf(`'${re}', '${to}', '${flags}')`, at);
      expect(at, re).toBeGreaterThan(0);
    }
  });
  it('uses no look-around and no capture group: the SQL engine has no look-around', () => {
    for (const [re] of URL_RULES) expect(re).not.toMatch(/[()\\]/);
  });
  it('refuses a Worker name that is not a plain name, and an empty list', () => {
    expect(() => buildSql([])).toThrow();
    expect(() => buildSql(["x') OR 1=1 --"])).toThrow();
  });
});

/** A made-up Cloudflare: remembers every write; its preview answers with the JS twin unless `engine` says otherwise. */
function fakeCloudflare(o: { engine?: (r: Rec) => Rec | null; job?: Rec; ignoreAttach?: boolean } = {}) {
  const job: Rec = { id: 7, name: 'ebda-workers-trace', dataset: 'workers_trace_events', enabled: true, filter: '{"where":{}}', destination_conf: 'r2://SECRET', output_options: { field_names: ['Event'], sample_rate: 1 }, ...o.job };
  const writes: { method: string; path: string; body: Rec }[] = [];
  const lines: string[] = [];
  const fetch = async (url: string, init: Rec) => {
    const path = url.split('/logpush/')[1] ?? '';
    const body = init.body ? JSON.parse(init.body) : undefined;
    const reply = (result: unknown) => ({ ok: true, status: 200, json: async () => ({ success: true, result }) });
    if (path === 'transformers/preview') {
      const row = (o.engine ?? clean)(body.input);
      return reply(row ? [row] : null);
    }
    if (init.method !== 'GET') writes.push({ method: init.method, path, body });
    if (path === 'jobs') return reply([{ id: 1, name: 'another' }, { ...job }]);
    if (path === 'jobs/7' && !o.ignoreAttach) Object.assign(job, body);
    if (path === 'transformers' && init.method === 'GET') return reply([]);
    return reply({ id: 42 });
  };
  return { job, writes, lines, ctx: { token: 't', account: 'a', workers: WORKERS, fields: FIELDS, fetch, log: (l: string) => lines.push(l) } };
}

describe('preview, attach, detach', () => {
  it('preview writes nothing', async () => {
    const cf = fakeCloudflare();
    await preview(cf.ctx);
    expect(cf.writes).toEqual([]);
  });
  it('attach clears the filter in the same request and keeps the other output options', async () => {
    const cf = fakeCloudflare();
    await attach(cf.ctx);
    expect(cf.writes.map((w) => `${w.method} ${w.path}`)).toEqual(['POST transformers', 'PUT jobs/7']);
    expect(cf.writes[1]?.body).toEqual({ enabled: true, filter: '', transformer_id: 42, output_options: { field_names: FIELDS, sample_rate: 1 } });
    expect(cf.lines.join('\n')).not.toContain('SECRET');
  });
  it('an engine that leaves a header in, or answers differently, stops attach before any write', async () => {
    for (const engine of [(r: Rec) => r, () => null, (r: Rec) => ({ ...clean(r), Event: {} })]) {
      const cf = fakeCloudflare({ engine });
      await expect(attach(cf.ctx)).rejects.toThrow(/preview refused/);
      expect(cf.writes).toEqual([]);
    }
  });
  it('attach fails loudly when the job does not show the transformer afterwards, and on a CSV job', async () => {
    await expect(attach(fakeCloudflare({ ignoreAttach: true }).ctx)).rejects.toThrow(/look at it now/);
    const csv = fakeCloudflare({ job: { output_options: { output_type: 'csv' } } });
    await expect(attach(csv.ctx)).rejects.toThrow(/NDJSON/);
    expect(csv.writes).toEqual([]);
  });
  it('detach puts the Worker filter back; without a transformer it does nothing', async () => {
    const cf = fakeCloudflare({ job: { transformer_id: 42, filter: '' } });
    await detach(cf.ctx);
    expect(cf.job.transformer_id).toBeNull();
    expect(JSON.parse(cf.job.filter).where.value).toEqual(WORKERS);
    const none = fakeCloudflare();
    await detach(none.ctx);
    expect(none.writes).toEqual([]);
  });
  it('an unknown mode is refused before any call', async () => {
    let called = false;
    await expect(main(['on'], { WORKERS: '["ebda-api"]', FIELDS: '[]' }, { fetch: async () => { called = true; } })).rejects.toThrow(/usage/);
    expect(called).toBe(false);
  });
});

describe('logpush-setup.sh leaves the step alone unless it is named', () => {
  /** Runs the script with a stand-in `curl` that answers from `job` and records its arguments. No network, no token. */
  function run(job: Rec, args: string[] = []) {
    const dir = mkdtempSync(join(tmpdir(), 'logpush-'));
    try {
      const lifecycle = { success: true, result: { rules: [{ id: 'expire-30d', enabled: true, conditions: { prefix: '' }, deleteObjectsTransition: { condition: { maxAge: 2592000 } } }, { id: 'expire-pdpl-exports-7d', enabled: true, conditions: { prefix: 'exports/' }, deleteObjectsTransition: { condition: { maxAge: 604800 } } }] } };
      writeFileSync(join(dir, 'lifecycle.json'), JSON.stringify(lifecycle));
      writeFileSync(join(dir, 'jobs.json'), JSON.stringify({ success: true, result: [job] }));
      writeFileSync(join(dir, 'curl'), `#!/usr/bin/env bash\nprintf '%s\\n' "$*" >> "${dir}/calls"\ncase "$*" in *lifecycle*) cat "${dir}/lifecycle.json" ;; *) cat "${dir}/jobs.json" ;; esac\n`);
      chmodSync(join(dir, 'curl'), 0o755);
      const r = spawnSync('bash', ['ops/logpush-setup.sh', ...args], { encoding: 'utf8', env: { ...process.env, PATH: `${dir}:${process.env.PATH}`, CF_API_TOKEN: 'made-up' } });
      const calls = existsSync(join(dir, 'calls')) ? readFileSync(join(dir, 'calls'), 'utf8') : '';
      return { code: r.status, out: `${r.stdout}${r.stderr}`, calls };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }
  const filter = JSON.stringify({ where: { key: 'ScriptName', operator: 'in', value: WORKERS } });
  const job = { id: 7, name: 'ebda-workers-trace', enabled: true, filter, output_options: { field_names: FIELDS } };

  it('a plain run on today’s job writes nothing and never names a transformer', () => {
    const r = run(job);
    expect(r.code, r.out).toBe(0);
    expect(r.out).toContain('skipped');
    expect(r.calls).not.toMatch(/PUT|POST|transformer/);
  });
  it('a plain run still updates a job whose field list is behind', () => {
    const r = run({ ...job, output_options: { field_names: ['Event'] } });
    expect(r.code, r.out).toBe(0);
    expect(r.calls).toMatch(/PUT .*logpush\/jobs\/7/);
    expect(r.calls).not.toContain('transformer');
  });
  it('a plain run never undoes an attached step', () => {
    const r = run({ ...job, filter: '', transformer_id: 42 });
    expect(r.code, r.out).toBe(0);
    expect(r.out).toContain('transformer 42 attached');
    expect(r.calls).not.toMatch(/PUT|POST/);
  });
  it('an unknown argument stops before any call', () => {
    const r = run(job, ['--clean']);
    expect(r.code).toBe(2);
    expect(r.calls).toBe('');
  });
});
