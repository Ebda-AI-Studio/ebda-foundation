import { describe, expect, it } from 'vitest';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { globToRegExp, guardTree } from '../ops/runtime-tests-guard.mjs';

const SRC = resolve(__dirname, '../ops/runtime-tests-guard.mjs');
function tree(files: Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), 'rtg-'));
  for (const [p, c] of Object.entries(files)) {
    mkdirSync(join(root, dirname(p)), { recursive: true });
    writeFileSync(join(root, p), c);
  }
  return root;
}
const WORKERS_CFG = `import { defineWorkersConfig } from '@cloudflare/vitest-pool-workers/config';\nexport default defineWorkersConfig({ test: { include: ['test/**/*.test.ts'], exclude: ['test/node/**'] } });`;
const NODE_CFG = `import { defineConfig } from 'vitest/config';\nexport default defineConfig({ test: { include: ['test/**/*.test.ts'] } });`;
const SURFACE = { 'runtime-tests.config.json': '{"surfaces":["money","tenant"]}' };
const good = () => tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG, 'test/orders.money.test.ts': 'import { env } from "cloudflare:test";', 'test/pure.test.ts': 'x' });
const whys = (r: { problems: { why: string }[] }) => r.problems.map((p) => p.why).join('\n');

describe('globToRegExp', () => {
  it('handles **, * and braces', () => {
    expect(globToRegExp('test/**/*.test.ts').test('test/a/b.test.ts')).toBe(true);
    expect(globToRegExp('test/**/*.test.ts').test('test/b.test.ts')).toBe(true);
    expect(globToRegExp('test/*.test.ts').test('test/a/b.test.ts')).toBe(false);
    expect(globToRegExp('src/**/*.{money,tenant}.test.ts').test('src/x/y.tenant.test.ts')).toBe(true);
  });
});

describe('runtime-tests-guard', () => {
  it('passes a compliant fixture (tagged tests are in a workers-pool config)', () => {
    const r = guardTree(good());
    expect(r.problems).toEqual([]);
    expect(r.tagged).toEqual(['test/orders.money.test.ts']);
  });
  it('accepts the // @runtime: workers comment tag', () => {
    const root = tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG, 'test/x.test.ts': '// @runtime: workers\nit("x",()=>{})' });
    expect(guardTree(root).tagged).toEqual(['test/x.test.ts']);
  });
  it('fails when the only vitest config is plain node', () => {
    const root = tree({ ...SURFACE, 'vitest.config.ts': NODE_CFG, 'test/orders.money.test.ts': 'x' });
    expect(whys(guardTree(root))).toMatch(/no vitest config names @cloudflare\/vitest-pool-workers/);
  });
  it('fails when a tagged test is outside the workers include or inside its exclude', () => {
    const root = tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG, 'test/node/a.money.test.ts': 'x', 'other/b.tenant.test.ts': 'x' });
    const r = guardTree(root);
    expect(r.problems.filter((p: { why: string }) => /not included by any workers-pool/.test(p.why)).map((p: { file: string }) => p.file).sort()).toEqual(['other/b.tenant.test.ts', 'test/node/a.money.test.ts']);
  });
  it('fails on look-alike database imports and node environment pins', () => {
    const root = tree({
      ...SURFACE, 'vitest.config.ts': WORKERS_CFG,
      'test/a.money.test.ts': `import { PGlite } from '@electric-sql/pglite';`,
      'test/b.tenant.test.ts': `import Database from "better-sqlite3";`,
      'test/c.money.test.ts': `// @vitest-environment node\nx`,
    });
    const w = whys(guardTree(root));
    expect(w).toMatch(/look-alike database `@electric-sql\/pglite`/);
    expect(w).toMatch(/look-alike database `better-sqlite3`/);
    expect(w).toMatch(/@vitest-environment node/);
  });
  it('fails on zero tagged tests when a surface is declared (either declaration form), passes when none declared', () => {
    expect(whys(guardTree(tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG, 'test/a.test.ts': 'x' })))).toMatch(/zero is never green/);
    expect(whys(guardTree(tree({ 'tenant-isolation.config.json': '{}', 'vitest.config.ts': WORKERS_CFG })))).toMatch(/zero is never green/);
    expect(guardTree(tree({ 'vitest.config.ts': NODE_CFG, 'test/a.test.ts': 'x' })).problems).toEqual([]);
  });
  it('CLI: exit 0 on compliant, 1 with file: why on a violation, 2 on bad usage', () => {
    const run = (root: string) => spawnSync('node', [SRC, '--root', root], { encoding: 'utf8' });
    expect(run(good()).status).toBe(0);
    const bad = run(tree({ ...SURFACE, 'vitest.config.ts': NODE_CFG, 'test/a.money.test.ts': 'x' }));
    expect(bad.status).toBe(1);
    expect(bad.stderr).toMatch(/a\.money\.test\.ts: tagged money\/tenant test is not included/);
    expect(spawnSync('node', [SRC, '--bogus', 'x'], { encoding: 'utf8' }).status).toBe(2);
  });
});

describe('mutation: removing a check lets the violation through (so the tests above would go red)', () => {
  function mutant(edit: (s: string) => string) {
    const dir = mkdtempSync(join(tmpdir(), 'rtg-mut-'));
    const p = join(dir, 'guard.mjs');
    const src = edit(readFileSync(SRC, 'utf8'));
    expect(src).not.toBe(readFileSync(SRC, 'utf8')); // the edit must actually change the file
    writeFileSync(p, src);
    return import(/* @vite-ignore */ p) as Promise<{ guardTree: (r: string) => { problems: unknown[] } }>;
  }
  it('pool assertion removed: a node-only config is wrongly accepted', async () => {
    const m = await mutant((s) => s.replace('const POOL_RE = /@cloudflare\\/vitest-pool-workers/;', 'const POOL_RE = /./;'));
    const root = tree({ ...SURFACE, 'vitest.config.ts': NODE_CFG, 'test/a.money.test.ts': 'x' });
    expect(guardTree(root).problems.length).toBeGreaterThan(0);
    expect(m.guardTree(root).problems).toEqual([]);
  });
  it('look-alike check removed: a pglite import is wrongly accepted', async () => {
    const m = await mutant((s) => s.replace('for (const m of src.matchAll(LOOKALIKE_RE))', 'for (const m of [])'));
    const root = tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG, 'test/a.money.test.ts': `import { PGlite } from 'pglite';` });
    expect(guardTree(root).problems.length).toBeGreaterThan(0);
    expect(m.guardTree(root).problems).toEqual([]);
  });
  it('zero-tests rule removed: an empty surface is wrongly accepted', async () => {
    const m = await mutant((s) => s.replace('if (declared && !tagged.length)', 'if (false)'));
    const root = tree({ ...SURFACE, 'vitest.config.ts': WORKERS_CFG });
    expect(guardTree(root).problems.length).toBeGreaterThan(0);
    expect(m.guardTree(root).problems).toEqual([]);
  });
});
