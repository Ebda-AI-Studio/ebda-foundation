import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { targetSizeIssues } from './design-guards';
import { watchPinnedTable } from './table';

const css = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
const rule = (sel: string) => css.split(`\n${sel} {`)[1]?.split('}')[0] ?? '';

describe('pinned actions column (TABLE-PINNED-ACTIONS-1222)', () => {
  it('only the table box scrolls, and it keeps focused controls clear of the pinned column', () => {
    expect(rule('.ebda-table-scroll')).toMatch(/overflow-x: auto/);
    expect(rule('.ebda-table-scroll')).toMatch(/max-inline-size: 100%/);
    expect(rule('.ebda-table-scroll')).toMatch(/scroll-padding-inline-end: var\(--ebda-pin-width/);
  });
  it('the last column is pinned to the end edge (both directions) on a solid ground', () => {
    const pin = rule('.ebda-pin-end');
    expect(pin).toMatch(/position: sticky; inset-inline-end: 0;/);
    expect(pin).toMatch(/background: var\(--ebda-table-ground, var\(--ebda-cream-app\)\);/);
    expect(pin).not.toMatch(/\b(left|right):|transparent|opacity/);
  });
  it('the hairline shows only while something is hidden behind the column', () => {
    expect(rule('.ebda-pin-end::before')).toMatch(/background: transparent/);
    expect(rule('.ebda-table-scroll[data-more] .ebda-pin-end::before')).toMatch(/background: var\(/);
  });
  it('controls in the column are 44 px touch areas', () => {
    expect(rule('.ebda-pin-end :is(a, button)')).toMatch(/min-block-size: 44px; min-inline-size: 44px;/);
    expect(targetSizeIssues(css)).toEqual([]);
  });

  function fakeBox(scrollWidth: number, scrollLeft: number) {
    const attrs = new Set<string>();
    const vars = new Map<string, string>();
    const listeners = new Map<string, (e: unknown) => void>();
    const box = {
      scrollWidth,
      clientWidth: 900,
      scrollLeft,
      style: { setProperty: (k: string, v: string) => void vars.set(k, v) },
      querySelector: (s: string) => (s === '.ebda-pin-end' ? { offsetWidth: 120 } : null),
      toggleAttribute: (name: string, on: boolean) => void (on ? attrs.add(name) : attrs.delete(name)),
      addEventListener: (type: string, fn: (e: unknown) => void) => void listeners.set(type, fn),
      removeEventListener: (type: string) => void listeners.delete(type),
    };
    return { box: box as unknown as HTMLElement, attrs, vars, listeners, state: box };
  }

  it('marks hidden columns until the end is reached, left to right and right to left', () => {
    for (const sign of [1, -1]) {
      const f = fakeBox(1000, 0);
      const stop = watchPinnedTable(f.box);
      expect(f.attrs.has('data-more')).toBe(true);
      expect(f.vars.get('--ebda-pin-width')).toBe('120px');
      f.state.scrollLeft = sign * 100;
      f.listeners.get('scroll')!({});
      expect(f.attrs.has('data-more')).toBe(false);
      stop();
      expect(f.listeners.size).toBe(0);
    }
    const fits = fakeBox(900, 0);
    watchPinnedTable(fits.box);
    expect(fits.attrs.has('data-more')).toBe(false);
  });

  it('scrolls a focused control into the clear, except one inside the pinned column', () => {
    const f = fakeBox(1000, 0);
    watchPinnedTable(f.box);
    const seen: string[] = [];
    const target = (name: string, pinned: boolean, keyboard = true) => ({
      matches: (s: string) => s === ':focus-visible' && keyboard,
      closest: () => (pinned ? {} : null),
      scrollIntoView: () => seen.push(name),
    });
    f.listeners.get('focusin')!({ target: target('cell link', false) });
    f.listeners.get('focusin')!({ target: target('row action', true) });
    f.listeners.get('focusin')!({ target: target('clicked link', false, false) });
    expect(seen).toEqual(['cell link']);
  });
  it('the 44 px guard reads the selector, not the comment above it (TAP-GUARD-COMMENTS-1222)', () => {
    expect(targetSizeIssues('/* a wide table, a box */\n.box { min-inline-size: 0; }')).toEqual([]);
    expect(targetSizeIssues('/* a box */\n.box a { min-inline-size: 0; }')).toHaveLength(1);
  });
  it('on phones the pinned column content is limited in width', () => {
    expect(css).toMatch(/@media \(max-width: 40rem\) \{\s*\.ebda-pin-end > \* \{ max-inline-size: 40vw;/);
  });
  it('says that the table header cannot stick below the page header', () => {
    expect(css).toContain('the table header cannot stay below the page header');
  });
});
