import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { BRAIN_INPUTS, compare, liveCommit } from '../ops/brain-drift.mjs';

const ROOT = resolve(__dirname, '..');
const inputs = BRAIN_INPUTS as string[];
const covered = (p: string) => inputs.some((i) => p === i || p.startsWith(`${i}/`));

describe('brain inputs', () => {
  it('cover every file the brain source imports from outside its own folder', () => {
    const walk = (d: string): string[] => readdirSync(d).flatMap((n) => (statSync(join(d, n)).isDirectory() ? walk(join(d, n)) : [join(d, n)]));
    const outside = walk(join(ROOT, 'os/cloud/brain/src')).filter((f) => /\.(ts|mjs|js)$/.test(f)).flatMap((f) =>
      [...readFileSync(f, 'utf8').matchAll(/(?:from|import)\s*\(?\s*['"](\.[^'"]+)['"]/g)].map((m) => relative(ROOT, resolve(dirname(f), m[1]!))).filter((p) => !p.startsWith('os/cloud/brain/')));
    expect(outside.length).toBeGreaterThanOrEqual(4);
    expect(outside.filter((p) => !covered(p) && !covered(`${p}.ts`))).toEqual([]);
  });
});

describe('compare', () => {
  let d = '';
  let first = '';
  const g = (...a: string[]) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@t', ...a], { cwd: d, encoding: 'utf8' }).trim();
  const commit = (file: string, text: string) => {
    mkdirSync(dirname(join(d, file)), { recursive: true });
    writeFileSync(join(d, file), text);
    g('add', '.');
    g('commit', '-qm', file);
    return g('rev-parse', 'HEAD');
  };
  beforeAll(() => {
    d = mkdtempSync(join(tmpdir(), 'brain-drift-'));
    g('init', '-q');
    first = commit('os/cloud/brain/src/a.ts', '1');
  });
  afterAll(() => rmSync(d, { recursive: true, force: true }));

  it('a later commit that changes no brain input is in sync; one that does is drift and names the file', () => {
    const docs = commit('docs/a.md', '1');
    expect(compare({ live: first, sha: docs, cwd: d }).inSync).toBe(true);
    const brain = commit('os/ops/lib/ebda-logs-core.mjs', '2');
    const r = compare({ live: first, sha: brain, cwd: d });
    expect(r.inSync).toBe(false);
    expect(r.why).toContain('os/ops/lib/ebda-logs-core.mjs');
    expect(compare({ live: brain, sha: brain, cwd: d }).inSync).toBe(true);
  });
  it('unknown is never in sync: no commit, a dirty build, a commit outside the history', () => {
    for (const live of ['', 'unknown', `${first}+dirty`, 'a'.repeat(40)]) expect(compare({ live, sha: first, cwd: d }).inSync, live).toBe(false);
  });
  it('an unreachable or failing /health gives no commit', async () => {
    expect(await liveCommit('https://x.test', async () => { throw new Error('down'); })).toBe('');
    expect(await liveCommit('https://x.test', async () => new Response('no', { status: 503 }))).toBe('');
    expect(await liveCommit('https://x.test', async () => Response.json({ commit: first }))).toBe(first);
  });
});
