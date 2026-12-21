import { describe, expect, it } from 'vitest';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
// @ts-expect-error plain .mjs without types
import { guardGraph, staticSpecifiers } from '../ops/worker-heavy-imports-guard.mjs';
import defaults from '../ops/worker-heavy-imports.default.json';

function tree(files: Record<string, string>) {
  const root = mkdtempSync(join(tmpdir(), 'whg-'));
  for (const [p, c] of Object.entries(files)) {
    mkdirSync(join(root, dirname(p)), { recursive: true });
    writeFileSync(join(root, p), c);
  }
  return root;
}
const CFG = { entries: ['src/worker.ts'] };
const run = (files: Record<string, string>, cfg: object = CFG) => guardGraph(tree(files), cfg, defaults);
const whys = (r: { problems: { chain: string[]; why: string }[] }) => r.problems.map(p => `${p.chain.join('>')}:${p.why}`).join('\n');

describe('staticSpecifiers', () => {
  it('sees static imports and re-exports, not dynamic import() or type-only imports', () => {
    const src = `import a from './a';\nimport './side';\nimport type { T } from './types';\nexport * from './re';\nexport type { U } from './u';\nconst x = await import('./lazy');\n// import y from './comment'\n`;
    expect(staticSpecifiers(src)).toEqual(['./a', './side', './re']);
  });
});

describe('worker-heavy-imports-guard', () => {
  it('passes a Worker whose heavy module is loaded on demand', () => {
    const r = run({
      'src/worker.ts': `import { route } from './routes';\nexport default { fetch: route };`,
      'src/routes.ts': `export const route = async () => { const { PDFDocument } = await import('pdf-lib'); return PDFDocument; };`,
    });
    expect(r.problems).toEqual([]);
    expect(r.visited).toBe(2);
  });

  it('fails a heavy package imported statically from the entry', () => {
    const r = run({ 'src/worker.ts': `import { PDFDocument } from 'pdf-lib';\nexport default {};` });
    expect(whys(r)).toContain('src/worker.ts>pdf-lib');
  });

  it('fails a heavy package reached through other files, and names the chain', () => {
    const r = run({
      'src/worker.ts': `import './a';`,
      'src/a.ts': `import { b } from './b.js';`,
      'src/b.ts': `import ExcelJS from 'exceljs/lib/x';`,
    });
    expect(whys(r)).toContain('src/worker.ts>src/a.ts>src/b.ts>exceljs/lib/x');
  });

  it('follows a path alias and an index file', () => {
    const r = run(
      { 'src/worker.ts': `import { x } from '@api/lib';`, 'src/lib/index.ts': `import 'jszip';` },
      { entries: ['src/worker.ts'], aliases: { '@api/': 'src/' } }
    );
    expect(whys(r)).toContain('jszip');
  });

  it('fails a heavy LOCAL file from the product config, but not when only a dynamic import reaches it', () => {
    const cfg = { entries: ['src/worker.ts'], heavy: [{ file: 'src/pdf/**', why: 'pdf renderer' }] };
    expect(whys(run({ 'src/worker.ts': `import './pdf/render';`, 'src/pdf/render.ts': 'export {}' }, cfg))).toContain('pdf renderer');
    expect(run({ 'src/worker.ts': `export const f = () => import('./pdf/render');`, 'src/pdf/render.ts': 'export {}' }, cfg).problems).toEqual([]);
  });

  it('an allow entry exempts a module, and a type-only import is ignored', () => {
    const files = { 'src/worker.ts': `import type { PDFDocument } from 'pdf-lib';\nimport 'jszip';` };
    expect(run(files).problems).toHaveLength(1);
    expect(run(files, { entries: ['src/worker.ts'], allow: [{ module: 'jszip', reason: 'needed by every request' }] }).problems).toEqual([]);
  });

  it('zero entries and a missing entry file are findings, never green', () => {
    expect(whys(run({ 'src/x.ts': '' }, { entries: [] }))).toContain('zero entries');
    expect(whys(run({ 'src/x.ts': '' }, { entries: ['src/nope.ts'] }))).toContain('does not exist');
  });

  it('a cycle terminates', () => {
    const r = run({ 'src/worker.ts': `import './a';`, 'src/a.ts': `import './worker';` });
    expect(r.problems).toEqual([]);
  });
});
