import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
// @ts-expect-error - plain .mjs script, no type declarations
import { main, scan } from '../ops/perf-habits-guard.mjs';

const roots: string[] = [];
afterEach(() => {
  for (const r of roots.splice(0)) rmSync(r, { recursive: true, force: true });
});

function repo(files: Record<string, string>): string {
  const root = mkdtempSync(join(tmpdir(), 'perf-habits-'));
  roots.push(root);
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
  }
  return root;
}
const run = (root: string, ...args: string[]) => {
  const out: string[] = [];
  const code = main(['--root', root, ...args], (line: string) => out.push(line));
  return { code, out: out.join('\n') };
};

const BAD: Record<string, [string, string]> = {
  'spinner-for-loading': ['src/List.tsx', 'export const L = () => isLoading ? <div><Spinner /></div> : <ul />;'],
  'search-without-cancel': [
    'src/Admin.tsx',
    'const [search, setSearch] = useState("");\nuseEffect(() => { apiGet(`/x?q=${search}`).then(set); }, [search]);',
  ],
  'offset-order-list': ['src/services/order.service.ts', 'db.select().from(orders).limit(20).offset(page * 20);'],
  'unshared-stale-refresh': ['src/cache.ts', 'if (stale) ctx.waitUntil(rebuild(key));\nreturn cached;'],
};
const GOOD: Record<string, [string, string]> = {
  'spinner-for-loading': ['src/Save.tsx', '<button>{isPending ? <Spinner /> : "Save"}</button>;\nconst s = isLoading ? <Skeleton /> : null;'],
  'search-without-cancel': [
    'src/Admin.tsx',
    'const [search, setSearch] = useState("");\nuseEffect(() => { const c = new AbortController(); fetch(url, { signal: c.signal }); }, [search]);',
  ],
  'offset-order-list': ['src/services/order.service.ts', 'db.select().from(orders).where(lt(orders.id, cursor)).limit(20);'],
  'unshared-stale-refresh': ['src/cache.ts', 'if (stale && !inFlight.has(key)) ctx.waitUntil(rebuild(key));'],
};

describe('perf-habits guard', () => {
  for (const [rule, [path, text]] of Object.entries(BAD)) {
    it(`sees ${rule}`, () => {
      expect(scan(repo({ [path]: text })).found[rule]).toEqual({ [path]: 1 });
    });
    it(`accepts the right way for ${rule}`, () => {
      const [good, goodText] = GOOD[rule]!;
      expect(scan(repo({ [good]: goodText })).found[rule]).toEqual({});
    });
  }

  it('sees the braced early return, and not a spinner inside a SubmitButton', () => {
    const root = repo({
      'src/A.tsx': 'function A() { if (isLoading) { return <Spinner />; } return <ul />; }',
      'src/B.tsx': 'const b = <SubmitButton>{isPending ? <Spinner /> : "Save"}</SubmitButton>;',
    });
    expect(scan(root).found['spinner-for-loading']).toEqual({ 'src/A.tsx': 1 });
  });

  it('reads "order" as a word of the path, and knows react-dom is a peer of next', () => {
    const offset = 'q.offset(20);';
    const root = repo({
      'src/reorder.ts': offset,
      'src/border.ts': offset,
      'src/purchaseOrder.ts': offset,
      'package.json': JSON.stringify({ dependencies: { next: '1', 'react-dom': '1' } }),
      'next.config.ts': "import type { NextConfig } from 'next';",
    });
    expect(scan(root).found['offset-order-list']).toEqual({ 'src/purchaseOrder.ts': 1 });
    expect(scan(root).names).toEqual({});
  });

  it('sees a dependency nothing names, and accepts one named by an import or a config', () => {
    const root = repo({
      'package.json': JSON.stringify({ dependencies: { used: '1', 'in-config': '1', ghost: '1' } }),
      'src/a.ts': "import x from 'used/sub';",
      'tailwind.config.js': 'module.exports = { plugins: [require("in-config")] };',
    });
    expect(scan(root).names).toEqual({ 'package.json': ['ghost'] });
  });

  it('keeps what was there, fails a new case, and never raises the baseline', () => {
    const [path, text] = BAD['offset-order-list']!;
    const root = repo({ [path]: text });
    expect(run(root).code).toBe(1); // no baseline is not green
    expect(run(root, '--init').code).toBe(0);
    expect(run(root).code).toBe(0);
    expect(run(root, '--init').code).toBe(2);
    writeFileSync(join(root, path), `${text}\n${text}`);
    expect(run(root).out).toContain('FAIL offset-order-list: src/services/order.service.ts has 2, allowed 1');
    run(root, '--lower');
    expect(run(root).code).toBe(1);
    writeFileSync(join(root, path), '');
    run(root, '--lower');
    expect(JSON.parse(readFileSync(join(root, 'perf-habits.baseline.json'), 'utf8'))['offset-order-list']).toEqual({});
  });

  it('is not green when there is nothing to scan', () => {
    expect(run(repo({ 'README.md': 'x' })).code).toBe(1);
  });
});
