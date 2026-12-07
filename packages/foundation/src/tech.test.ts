import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { TECH } from './tech';
import { cssIssues, fontFamilyIssues, orangeIssues, targetSizeIssues, arabicSpacingIssues } from './design-guards';

const css = readFileSync(new URL('./tech.css', import.meta.url), 'utf8');
const lum = (h: string) => { const c = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255).map((x) => (x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4)); return 0.2126 * c[0]! + 0.7152 * c[1]! + 0.0722 * c[2]!; };
const ratio = (a: string, b: string) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x! + 0.05) / (y! + 0.05); };
const token = (n: string) => new RegExp(`--ebda-tech-${n}:\\s*([^;]+);`).exec(css)?.[1]?.trim();

describe('tech language (HERO-OK-1)', () => {
  it('night ground tokens equal TECH, the values of the approved home', () => {
    expect(token('canvas')).toBe(TECH.canvas);
    expect(token('panel')).toBe(TECH.panel);
    expect(token('raise')).toBe(TECH.raise);
    expect(token('line')).toBe(TECH.line);
    expect(token('line-strong')).toBe(TECH.lineStrong);
    expect(token('fg')).toBe(TECH.fg);
    expect(token('muted')).toBe(TECH.muted);
    expect(token('lift')).toBe(TECH.lift);
  });
  it('text on the night ground is AA (fg 18:1, muted 9:1, lift 8.8:1 as measured in the docs)', () => {
    expect(ratio(TECH.fg, TECH.canvas)).toBeGreaterThanOrEqual(17);
    expect(ratio(TECH.muted, TECH.canvas)).toBeGreaterThanOrEqual(8.5);
    expect(ratio(TECH.lift, TECH.canvas)).toBeGreaterThanOrEqual(8.5);
    expect(ratio(TECH.muted, TECH.panel)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(TECH.lift, TECH.panel)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(TECH.lineStrong, TECH.canvas)).toBeGreaterThanOrEqual(3); // chip borders are UI components (1.4.11)
  });
  it('motion tokens equal TECH.motion and the brass light equals TECH.light', () => {
    expect(token('step')).toBe(`${TECH.motion.step}s`);
    expect(token('line-dur')).toBe(`${TECH.motion.lineDur}s`);
    expect(token('delay')).toBe(`${TECH.motion.delay}s`);
    expect(token('stagger')).toBe(`${TECH.motion.stagger}s`);
    expect(token('snap')).toBe(`${TECH.motion.snapPx}px`);
    const [a, b] = TECH.light.alpha;
    expect(css).toContain(`radial-gradient(closest-side, rgb(${TECH.light.rgb} / ${a}), rgb(${TECH.light.rgb} / ${b}) ${TECH.light.stops[1]}%, transparent ${TECH.light.stops[2]}%)`);
    expect(css.match(/radial-gradient\(/g)).toHaveLength(1); // one brass light per page, nothing else glows
  });
  it('event chips: 152px, 14px gap, three of four on phones', () => {
    expect(css).toContain(`inline-size: ${TECH.events.widthPx}px; --ebda-gap: ${TECH.events.gapPx}px`);
    expect(css).toContain('.ebda-events li[data-ev="last"] { display: none; }');
  });
  it('every animation and transition sits under prefers-reduced-motion: no-preference (reduced motion = finished state)', () => {
    const outside = css.replace(/@media \(prefers-reduced-motion: no-preference\) \{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\}/g, '');
    expect(outside).not.toMatch(/(?<![\w-])animation(?:-name)?\s*:|(?<![\w-])transition\s*:/);
    expect(css).toContain('@media (prefers-reduced-motion: no-preference)');
  });
  it('motion is transform and opacity only (no layout properties in keyframes)', () => {
    for (const k of css.match(/@keyframes[^{]+\{(?:[^{}]|\{[^{}]*\})*\}/g) ?? []) expect(k).not.toMatch(/\b(?:width|height|top|left|right|margin|padding|inline-size|block-size)\s*:/);
  });
  it('RTL: sides are logical except the chip positions (left/right are the screen sides of the product, mirrored by data-side in markup)', () => {
    expect(css).not.toMatch(/text-align:\s*(?:left|right)/);
    expect(css).toContain('border-block-end: 1px solid var(--ebda-tech-line)');
  });
  it('the header night state exists and returns to the page header after the hero', () => {
    expect(css).toContain(':root:has(.ebda-hero-night):not([data-hero-over="false"]) .ebda-header');
  });
  it('passes the foundation design guards (glow allowed once, with a reason; no orange, one family, 44px, no Arabic spacing)', () => {
    expect(cssIssues(css)).toEqual([]);
    expect(orangeIssues(css)).toEqual([]);
    expect(fontFamilyIssues(css)).toEqual([]);
    expect(targetSizeIssues(css)).toEqual([]);
    expect(arabicSpacingIssues(css)).toEqual([]);
    expect(cssIssues(css.replace(/\/\* design-allow: bg-glow[^*]*\*\/\n/, '')).map((i) => i.rule)).toEqual(['bg-glow']);
  });
});
