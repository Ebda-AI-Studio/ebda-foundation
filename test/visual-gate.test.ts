import { describe, it, expect } from 'vitest';
import { spawnSync } from 'node:child_process';
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
// @ts-expect-error plain .mjs without types
import { checkVisualPr, visualFiles, globToRegex, loadConfig } from '../ci/pr-quality/visual-gate.mjs';

const config = loadConfig('ci/pr-quality/visual-paths.json');
const GOOD = 'x\nDirection: D-GOLD-2\nSide-by-side: https://example.com/sheet/123\n';

describe('visual-gate (canon M06)', () => {
  it('a non-visual PR needs nothing', () => expect(checkVisualPr({ body: '', files: ['ops/merge-gate.sh', 'lib/foundation.mjs'], config })).toEqual([]));
  it('a visual path without Direction and sheet link fails with both problems', () => {
    const p = checkVisualPr({ body: 'just words', files: ['apps/store/storefront/Hero.tsx'], config });
    expect(p.join('\n')).toMatch(/Direction/); expect(p.join('\n')).toMatch(/Side-by-side/);
  });
  it('passes with a Direction id and an https sheet link', () => expect(checkVisualPr({ body: GOOD, files: ['apps/marketing/page.tsx'], config })).toEqual([]));
  it('placeholder direction ids and non-https links fail', () => {
    expect(checkVisualPr({ body: 'Direction: TBD\nSide-by-side: https://a.b/c', files: ['x/marketing/a.ts'], config }).join()).toMatch(/Direction/);
    expect(checkVisualPr({ body: 'Direction: D1\nSide-by-side: http://a.b/c', files: ['x/marketing/a.ts'], config }).join()).toMatch(/Side-by-side/);
    expect(checkVisualPr({ body: 'Direction: <id>\nSide-by-side: https://a.b/c', files: ['x/marketing/a.ts'], config }).join()).toMatch(/Direction/);
  });
  it('a Direction inside a code block or comment does not count', () => {
    expect(checkVisualPr({ body: '```\nDirection: D1\nSide-by-side: https://a.b/c\n```', files: ['a.css'], config }).length).toBe(2);
    expect(checkVisualPr({ body: '<!-- Direction: D1 -->\nSide-by-side: https://a.b/c', files: ['a.css'], config }).length).toBe(1);
  });
  it('tests and markdown under a visual path are excluded', () => {
    expect(visualFiles(['apps/marketing/a.test.tsx', 'apps/marketing/README.md', 'apps/marketing/__tests__/x.ts'], config)).toEqual([]);
    expect(visualFiles(['apps/marketing/a.tsx', 'apps/admin/orders/Table.tsx', 'apps/admin/lib/api.ts'], config)).toEqual(['apps/marketing/a.tsx', 'apps/admin/orders/Table.tsx']);
  });
  it('glob semantics', () => {
    expect(globToRegex('**/marketing/**').test('marketing/a.ts')).toBe(true);
    expect(globToRegex('design/**').test('design/tokens/a.json')).toBe(true);
    expect(globToRegex('*.css').test('a/b.css')).toBe(false);
  });
  it('CLI: exits 1 on a visual PR without the fields, 0 with them, 1 on an unreadable config', () => {
    const run = (env: Record<string, string>, args: string[] = []) => spawnSync('node', ['ci/pr-quality/visual-gate.mjs', ...args], { env: { ...process.env, ...env }, encoding: 'utf8' });
    expect(run({ PR_BODY: '', CHANGED_FILES: 'apps/marketing/a.tsx' }).status).toBe(1);
    expect(run({ PR_BODY: GOOD, CHANGED_FILES: 'apps/marketing/a.tsx' }).status).toBe(0);
    expect(run({ PR_BODY: '', CHANGED_FILES: 'ops/x.sh' }).status).toBe(0);
    const d = mkdtempSync(join(tmpdir(), 'vg-'));
    try {
      writeFileSync(join(d, 'bad.json'), '{ nope');
      expect(run({ PR_BODY: GOOD, CHANGED_FILES: 'ops/x.sh' }, ['--config', join(d, 'bad.json')]).status).toBe(1);
      writeFileSync(join(d, 'empty.json'), '{"paths":[]}');
      expect(run({ PR_BODY: GOOD, CHANGED_FILES: 'ops/x.sh' }, ['--config', join(d, 'empty.json')]).status).toBe(1);
    } finally { rmSync(d, { recursive: true, force: true }); }
  });
  it('the workflow runs the gate as a pr-quality job', () => {
    expect(readFileSync('.github/workflows/pr-quality.yml', 'utf8')).toMatch(/visual-gate\.mjs/);
  });
});
