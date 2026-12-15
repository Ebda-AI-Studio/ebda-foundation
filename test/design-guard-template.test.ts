import { spawnSync } from 'node:child_process';
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';

// design/design-guard.test.template.ts must be instantiable by a consumer repo: instantiate it over a clean and a dirty fixture product and run it for real.
const ROOT = resolve(__dirname, '..');
const made: string[] = [];

function run(variant: 'clean' | 'dirty'): { status: number | null; out: string } {
  const d = mkdtempSync(join(tmpdir(), 'dg-consumer-'));
  made.push(d);
  cpSync(join(ROOT, 'test/fixtures/design-guard-consumer', variant), d, { recursive: true });
  mkdirSync(join(d, 'public'), { recursive: true });
  for (const [dst, src] of [['logo.svg', '03d-symbol-gold.svg'], ['icon.svg', '05d-favicon-32.svg']] as const) cpSync(join(ROOT, 'packages/foundation/assets/brand', src), join(d, 'public', dst));
  mkdirSync(join(d, 'tests'), { recursive: true });
  const tpl = readFileSync(join(ROOT, 'design/design-guard.test.template.ts'), 'utf8').replaceAll('<vendored-path>', join(ROOT, 'packages/foundation/src'));
  writeFileSync(join(d, 'tests/design-guard.test.ts'), tpl);
  symlinkSync(join(ROOT, 'node_modules'), join(d, 'node_modules'));
  const r = spawnSync(process.execPath, [join(ROOT, 'node_modules/vitest/vitest.mjs'), 'run', '--root', d], { cwd: d, encoding: 'utf8', env: { ...process.env, NO_COLOR: '1', FORCE_COLOR: '0' } });
  // strip ANSI colour codes: CI sets FORCE_COLOR and vitest then colours the summary line
  // eslint-disable-next-line no-control-regex
  return { status: r.status, out: (r.stdout + r.stderr).split('\u001b[').map((p, i) => (i === 0 ? p : p.slice(p.indexOf('m') + 1))).join('') };
}

afterAll(() => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

describe('design guard template', () => {
  it('passes on a clean product', () => {
    const r = run('clean');
    expect(r.out).toMatch(/Tests\s+12 passed/);
    expect(r.status).toBe(0);
  }, 60_000);
  it('fails on a dirty product: target size, second font, orange', () => {
    const r = run('dirty');
    expect(r.status).not.toBe(0);
    for (const t of ['interactive targets', 'one font family', 'no orange hue', 'foundation colours come from', 'the surface loads tokens.css', 'info is steel']) expect(r.out).toContain(t);
  }, 60_000);
});
