import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { gzipSync } from 'node:zlib';
import { afterAll, describe, expect, it, vi } from 'vitest';
// @ts-expect-error plain .mjs without types
import { judgeWeight, main, measureScripts, suggestedBudget } from '../ops/script-weight-check.mjs';
// @ts-expect-error plain .mjs without types
import { OPS_FILES } from '../lib/foundation.mjs';

const root = mkdtempSync(join(tmpdir(), 'script-weight-'));
afterAll(() => rmSync(root, { recursive: true, force: true }));

// random bytes do not compress, so the gzip size is close to the raw size and the thresholds are easy to place
const app = join(root, 'dist');
mkdirSync(join(app, 'chunks'), { recursive: true });
const a = randomBytes(4000);
const b = randomBytes(2000);
writeFileSync(join(app, 'a.js'), a);
writeFileSync(join(app, 'chunks', 'b.mjs'), b);
writeFileSync(join(app, 'style.css'), randomBytes(9000));
writeFileSync(join(app, 'a.js.map'), randomBytes(9000));
const total = gzipSync(a).length + gzipSync(b).length;

const config = (budgetGzipBytes: unknown, dir = 'dist') => {
  const file = join(root, 'script-weight.json');
  writeFileSync(file, JSON.stringify({ web: { dir, budgetGzipBytes } }));
  return file;
};
const run = (argv: string[]) => {
  vi.stubEnv('GITHUB_STEP_SUMMARY', ''); // CI sets it: these made-up results must not reach the job summary
  const out = vi.spyOn(console, 'log').mockImplementation(() => {});
  const err = vi.spyOn(console, 'error').mockImplementation(() => {});
  const exit = main(argv);
  const text = [...out.mock.calls, ...err.mock.calls].join('\n');
  out.mockRestore();
  err.mockRestore();
  return { exit, text };
};

describe('script weight budget (row 3701, OPTIMIZE-1221)', () => {
  it('adds up the gzip size of every script under the folder, and nothing else', () => {
    expect(measureScripts(app)).toEqual({ files: 2, gzipBytes: total });
  });
  it('warns from 95 % of the budget and fails only above 100 %', () => {
    expect(judgeWeight(949, 1000)).toBe('ok');
    expect(judgeWeight(950, 1000)).toBe('warn');
    expect(judgeWeight(1000, 1000)).toBe('warn');
    expect(judgeWeight(1001, 1000)).toBe('fail');
  });
  it('FAILS a build over its budget', () => {
    const r = run(['--config', config(total - 1)]);
    expect(r.exit).toBe(1);
    expect(r.text).toContain('::error');
  });
  it('passes at the budget with a warning, and quietly well under it', () => {
    expect(run(['--config', config(total)]).text).toContain('::warning');
    const ok = run(['--config', config(total * 2)]);
    expect(ok.exit).toBe(0);
    expect(ok.text).not.toContain('::');
  });
  it('a budget taken from the measured size starts below the warning line', () => {
    expect(judgeWeight(total, suggestedBudget(total))).toBe('ok');
    expect(run(['--measure', app]).text).toContain(String(suggestedBudget(total)));
  });
  it('nothing measured is never green: no folder, no scripts, no budget, unknown app', () => {
    mkdirSync(join(root, 'empty'), { recursive: true });
    expect(run(['--config', config(1000, 'gone')]).exit).toBe(1);
    expect(run(['--config', config(1000, 'empty')]).exit).toBe(1);
    expect(run(['--config', config(undefined)]).exit).toBe(2);
    expect(run(['--config', config(1000), '--app', 'nope']).exit).toBe(2);
    expect(run(['--config', join(root, 'none.json')]).exit).toBe(2);
    expect(run([]).exit).toBe(2);
  });
  it('is vendored to products', () => {
    expect(OPS_FILES).toContain('script-weight-check.mjs');
  });
});
