import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { spinnerIssues } from './design-guards';
import { skeletonDetailHtml, skeletonHtml, skeletonRowsHtml } from './loading';

describe('the one loading state', () => {
  it('announces the region once and hides the blocks', () => {
    const html = skeletonRowsHtml('Loading "orders"', 3);
    expect(html).toContain('role="status" aria-label="Loading &quot;orders&quot;"');
    expect(html.match(/aria-hidden="true"/g)).toHaveLength(3);
    expect(() => skeletonHtml(' ', [])).toThrow(/label/);
  });
  it('takes the real height, and keeps the blocks in the order and columns given', () => {
    const html = skeletonDetailHtml('x', [{ shape: 'panel' }, { height: 72 }], [{ shape: 'card' }]);
    expect(html.match(/data-shape="\w+"/g)).toEqual(['data-shape="panel"', 'data-shape="row"', 'data-shape="card"']);
    expect(html).toContain('--ebda-skeleton-h:72px');
    expect(html.match(/<div>/g)).toHaveLength(2);
  });
  it('every class it writes is styled, with the 56 / 96 / 160 sizes and a still state under reduced motion', () => {
    const css = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
    for (const c of ['.ebda-skeleton {', '.ebda-skeleton-rows', '.ebda-skeleton-detail']) expect(css).toContain(c);
    expect(css).toContain('var(--ebda-skeleton-h, 56px)');
    expect(css).toContain("[data-shape='card'] { --ebda-skeleton-h: 96px");
    expect(css).toContain("[data-shape='panel'] { --ebda-skeleton-h: 160px");
    expect(css).toMatch(/prefers-reduced-motion: reduce\) \{ \.ebda-skeleton \{ animation: none; \}/);
  });
});

describe('spinnerIssues', () => {
  it('reports a spinner that stands for a region', () => {
    expect(spinnerIssues('if (loading) return <div className="p-4"><Loader2 className="animate-spin" /></div>;')).toHaveLength(1);
    expect(spinnerIssues('<button>Save</button>\n<Spinner />')).toHaveLength(1);
  });
  it('accepts a spinner inside a button, an import, and a reasoned exception', () => {
    expect(spinnerIssues('<Button disabled={busy}>\n  {busy && <Loader2 className="animate-spin" />}\n  Save\n</Button>')).toEqual([]);
    expect(spinnerIssues("import { Loader2 } from 'lucide-react';")).toEqual([]);
    expect(spinnerIssues('{/* design-allow: region-spinner - the upload runs inside this tile */}\n<Spinner />')).toEqual([]);
  });
});
