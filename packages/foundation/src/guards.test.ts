import { describe, expect, it } from 'vitest';
import { baselineViolations, countRule, iconGlyphIssues, navIssues, stripComments } from './guards';

describe('design guard rules', () => {
  it('G1 raw palette', () => {
    expect(countRule('G1', '<p className="text-red-500 bg-emerald-50/10">')).toBe(2);
    expect(countRule('G1', '<p className="text-destructive-ink bg-primary/10">')).toBe(0);
    expect(countRule('G1', 'className="hover:text-gray-900 dark:bg-blue-900/30"')).toBe(2);
    expect(countRule('G1', '// text-red-500 in a comment\nconst a = 1;')).toBe(0);
  });
  it('G2 one-off sizes', () => {
    expect(countRule('G2', 'className="text-[13px] sm:text-sm"')).toBe(1);
    expect(countRule('G2', 'className="text-xs"')).toBe(0);
  });
  it('G3 hex', () => {
    expect(countRule('G3', "style={{ color: '#a6b0ac' }}")).toBe(1);
    expect(countRule('G3', "href='#abc'")).toBe(0);
  });
  it('G4 bare rounded', () => {
    expect(countRule('G4', 'className="rounded border"')).toBe(1);
    expect(countRule('G4', 'className="rounded-md rounded-full"')).toBe(0);
    expect(countRule('G4', 'className="sm:rounded"')).toBe(1);
  });
  it('G5 tracking', () => {
    expect(countRule('G5', 'className="tracking-tight font-bold"')).toBe(1);
    expect(countRule('G5', 'className="tracking-normal"')).toBe(0);
  });
  it('G9 page-container caps (FLUID-SIZING-1)', () => {
    expect(countRule('G9', 'className="mx-auto max-w-5xl space-y-6"')).toBe(1);
    expect(countRule('G9', 'className="max-w-2xl md:max-w-7xl max-w-[1200px] max-w-[60rem] max-w-screen-xl"')).toBe(5);
    expect(countRule('G9', 'className="max-w-md max-w-xs max-w-none max-w-full ebda-page-reading"')).toBe(0);
  });
  it('G10 fixed px widths (FLUID-SIZING-1)', () => {
    expect(countRule('G10', 'className="w-[480px] min-w-[320px] lg:w-[1024px]"')).toBe(3);
    expect(countRule('G10', 'className="w-[20px] w-72 w-full w-[50%] max-w-[400px]"')).toBe(0);
  });
  it('G9/G10 shrink-only baseline: a consumer may not add a new page cap', () => {
    expect(baselineViolations({ 'a.tsx': countRule('G9', 'max-w-4xl max-w-5xl') }, { 'a.tsx': 1 })).toEqual(['a.tsx: 2 > 1']);
    expect(baselineViolations({ 'new.tsx': countRule('G9', 'max-w-3xl') }, {})).toEqual(['new.tsx: 1 > 0']);
    expect(baselineViolations({ 'a.tsx': countRule('G9', 'ebda-page-reading') }, { 'a.tsx': 1 })).toEqual([]);
  });
  it('G6 nav items', () => {
    const bad = '<Link data-ui="nav" className="flex min-h-9 rounded-lg" />';
    const good = '<Link data-ui="nav" className={navItemClasses({ kind: "rail", active })} />';
    expect(navIssues('a.tsx', bad, ['navItemClasses'])).toEqual(['a.tsx:1']);
    expect(navIssues('a.tsx', good, ['navItemClasses'])).toEqual([]);
  });
});

describe('G7 icon glyphs (UIUX F1)', () => {
  const glyphs = ['↑', '↓', '◉', '◌', '⧉', '✕', '⋮', '▼', '◀', '▶', '↶', '↷'];
  it('flags every banned glyph in JSX text and in a string child, with its line', () => {
    for (const g of glyphs) {
      expect(iconGlyphIssues('a.tsx', `const x = (\n<button>${g}</button>\n);`), g).toEqual(['a.tsx:2']);
      expect(iconGlyphIssues('a.tsx', `<span>{'${g}'}</span>`), g).toEqual(['a.tsx:1']);
    }
  });
  it('flags mixed text and string literals inside JSX expressions', () => {
    expect(iconGlyphIssues('a.tsx', '<b>\u2715 {label}</b>')).toEqual(['a.tsx:1']);
    expect(iconGlyphIssues('a.tsx', '<b>{label} \u2191</b>')).toEqual(['a.tsx:1']);
    expect(iconGlyphIssues('a.tsx', '<b>{open ? "\u25BC" : "\u25B6"}</b>')).toEqual(['a.tsx:1']);
    expect(iconGlyphIssues('a.tsx', '<b>\n  {label}\n  \u22EE\n</b>')).toEqual(['a.tsx:3']);
  });
  it('lets lucide icons, prose, comments, attribute strings and data strings through', () => {
    expect(iconGlyphIssues('a.tsx', '<button><ArrowUp size={16} /></button>')).toEqual([]);
    expect(iconGlyphIssues('a.tsx', '// ↑ up\n/* ✕ */\n<b>ok</b>')).toEqual([]);
    expect(iconGlyphIssues('a.tsx', '<b title="↑">x</b>')).toEqual([]);
    expect(iconGlyphIssues('a.ts', 'const arrow = "↑";')).toEqual([]);
    expect(iconGlyphIssues('a.tsx', '<p>Orders → shipped</p>')).toEqual([]);
  });
  it('a baseline may only shrink: growth and a new file are violations', () => {
    expect(baselineViolations({ 'a.tsx': 2 }, { 'a.tsx': 3 })).toEqual([]);
    expect(baselineViolations({ 'a.tsx': 4 }, { 'a.tsx': 3 })).toEqual(['a.tsx: 4 > 3']);
    expect(baselineViolations({ 'b.tsx': 1 }, {})).toEqual(['b.tsx: 1 > 0']);
  });
});

describe('linear scans (CodeQL js/polynomial-redos)', () => {
  const ms = (f: () => unknown) => { const t = performance.now(); f(); return performance.now() - t; };
  it('stripComments, iconGlyphIssues stay fast on 100k adversarial characters', () => {
    for (const bad of ['a/*'.repeat(33_000), '/*'.repeat(50_000), '//'.repeat(50_000), '>'.repeat(100_000), '<b>'.repeat(33_000), ':'.repeat(50_000) + '//']) {
      expect(ms(() => stripComments(bad)), bad.slice(0, 6)).toBeLessThan(100);
      expect(ms(() => iconGlyphIssues('a.tsx', bad)), bad.slice(0, 6)).toBeLessThan(100);
    }
  });
  it('stripComments keeps its behaviour', () => {
    expect(stripComments('a /* x\ny */ b // c\nd')).toBe('a     \n     b     \nd');
    expect(stripComments('u = "http://x" /* open')).toBe('u = "http://x" /* open');
  });
});
