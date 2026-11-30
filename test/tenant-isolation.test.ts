import { describe, expect, it } from 'vitest';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { coverageTree, lintTree, rawSqlSites, tablesFromSql } from '../ops/tenant-isolation.mjs';
// @ts-expect-error plain .mjs without types
import { assertTenantIsolation, assertUnresolvedStoreThrows } from '../ops/two-store.mjs';

const CLI = resolve(__dirname, '../ops/tenant-isolation.mjs');
function tree(files: Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), 'ti-'));
  for (const [p, c] of Object.entries(files)) {
    mkdirSync(join(root, dirname(p)), { recursive: true });
    writeFileSync(join(root, p), c);
  }
  return root;
}
const CFG = { layerDirs: ['src/db'], exemptTables: ['stores'] };

describe('rawSqlSites', () => {
  it('flags prepare(, sql.exec(, exec("SQL"), sql`` and ignores regex.exec, comments and reasoned ignores', () => {
    const kinds = (s: string) => rawSqlSites(s).map((x: { kind: string }) => x.kind);
    expect(kinds('db.prepare("SELECT 1")')).toEqual(['prepare(']);
    expect(kinds('this.ctx.storage.sql.exec(q, id)')).toEqual(['sql.exec(']);
    expect(kinds('x.exec(`DELETE FROM t`)')).toEqual(['exec(']);
    expect(kinds('const r = sql`select 1`')).toEqual(['sql`']);
    expect(kinds('const m = /a/.exec(str)')).toEqual([]);
    expect(kinds('// db.prepare("x")')).toEqual([]);
    expect(kinds('db.prepare(q) // tenant-lint-ignore: cron sweep is cross-tenant by design, Ruling X')).toEqual([]);
    expect(rawSqlSites('db.prepare(q) // tenant-lint-ignore')[0].text).toContain('reason is required');
  });
});

describe('lintTree', () => {
  it('passes when raw SQL lives only in the layer or in tests; fails (naming file:line) when it leaks into a route', () => {
    const ok = tree({ 'src/db/orders.ts': 'db.prepare("SELECT 1")', 'src/routes/a.ts': 'repo.orders(storeId)', 'src/routes/a.test.ts': 'db.prepare("seed")' });
    expect(lintTree(ok, CFG)).toEqual([]);
    const bad = tree({ 'src/db/orders.ts': 'db.prepare("SELECT 1")', 'src/routes/a.ts': 'const x = 1\ndb.prepare("SELECT * FROM orders")' });
    const f = lintTree(bad, CFG);
    expect(f).toHaveLength(1);
    expect(f[0]).toMatchObject({ file: 'src/routes/a.ts', line: 2 });
  });
  it('mutation: shrinking the allowed dirs turns a clean tree red', () => {
    const t = tree({ 'src/db/orders.ts': 'db.prepare("SELECT 1")' });
    expect(lintTree(t, CFG)).toEqual([]);
    expect(lintTree(t, { layerDirs: ['src/other'] })).toHaveLength(1);
  });
  it('refuses a config with no layerDirs (no safe default)', () => {
    expect(() => lintTree(tree({}), {})).toThrow(/layerDirs is required/);
  });
});

describe('coverage', () => {
  const mig = 'CREATE TABLE stores (id TEXT);\nCREATE TABLE IF NOT EXISTS orders (\n id TEXT,\n store_id TEXT NOT NULL,\n total INTEGER DEFAULT (1)\n);\n';
  it('parses tables and the tenant key, including nested parentheses', () => {
    expect(tablesFromSql(mig, 'store_id')).toEqual([{ table: 'stores', hasKey: false }, { table: 'orders', hasKey: true }]);
    expect(tablesFromSql('CREATE TABLE x (a INT, my_store_id INT);', 'store_id')[0].hasKey).toBe(false);
  });
  it('passes: every non-exempt table has the key and no source outside the layer names it', () => {
    const t = tree({ 'migrations/0001.sql': mig, 'src/db/orders.ts': 'db.prepare("SELECT * FROM orders WHERE store_id = ?")', 'src/routes/a.ts': 'repo.orders()' });
    expect(coverageTree(t, CFG).problems).toEqual([]);
  });
  it('mutations: a table without the key, and a route naming a tenant table, each go red', () => {
    const noKey = tree({ 'migrations/0001.sql': mig + 'CREATE TABLE notes (id TEXT, body TEXT);' });
    expect(coverageTree(noKey, CFG).problems[0].why).toMatch(/`notes` has no `store_id`/);
    const leak = tree({ 'migrations/0001.sql': mig, 'src/routes/a.ts': 'x("SELECT * FROM orders")' });
    expect(coverageTree(leak, CFG).problems[0].why).toMatch(/tenant table `orders` in SQL outside/);
  });
});

describe('CLI', () => {
  it('lint: 0 clean, 1 on a leak, 2 without config', () => {
    const cfg = JSON.stringify(CFG);
    const clean = tree({ 'tenant-isolation.config.json': cfg, 'src/db/a.ts': 'db.prepare("x")' });
    expect(spawnSync('node', [CLI, 'lint', '--root', clean], { encoding: 'utf8' }).status).toBe(0);
    const bad = tree({ 'tenant-isolation.config.json': cfg, 'src/a.ts': 'db.prepare("x")' });
    const r = spawnSync('node', [CLI, 'lint', '--root', bad], { encoding: 'utf8' });
    expect(r.status).toBe(1);
    expect(r.stderr).toContain('src/a.ts:1');
    expect(spawnSync('node', [CLI, 'lint', '--root', tree({})], { encoding: 'utf8' }).status).toBe(2);
    const cov = tree({ 'tenant-isolation.config.json': cfg, 'migrations/1.sql': 'CREATE TABLE n (id TEXT);' });
    expect(spawnSync('node', [CLI, 'coverage', '--root', cov], { encoding: 'utf8' }).status).toBe(1);
  });
});

describe('two-store helper', () => {
  type Row = { id: number; store: string };
  const makeLayer = (scoped: boolean) => {
    const rows: Row[] = [];
    let n = 0;
    return {
      createStore: async (l: string) => `store-${l}`,
      seed: async (s: string) => void rows.push({ id: ++n, store: s }),
      read: async (s: string) => {
        if (!s || s === 'no-such-store') throw new Error('unresolved store');
        return scoped ? rows.filter((r) => r.store === s) : [...rows];
      },
      ownerOf: (r: Row) => r.store,
    };
  };
  it('passes a scoped layer; MUTATION: the same layer without the scope goes red', async () => {
    await expect(assertTenantIsolation(makeLayer(true))).resolves.toBeUndefined();
    await expect(assertTenantIsolation(makeLayer(false))).rejects.toThrow(/store scope is missing/);
  });
  it('refuses a vacuous pass and identical store ids', async () => {
    const l = makeLayer(true);
    await expect(assertTenantIsolation({ ...l, seed: async () => undefined })).rejects.toThrow(/vacuous/);
    await expect(assertTenantIsolation({ ...l, createStore: async () => 'same' })).rejects.toThrow(/distinct/);
  });
  it('unresolved ids must throw; MUTATION: a default-to-first layer goes red', async () => {
    const l = makeLayer(true);
    await expect(assertUnresolvedStoreThrows(l.read)).resolves.toBeUndefined();
    await expect(assertUnresolvedStoreThrows(async () => [{ id: 1, store: 'first' }])).rejects.toThrow(/did not throw/);
  });
});
