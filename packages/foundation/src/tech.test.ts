import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { TECH } from './tech';
// @ts-expect-error plain .mjs library of the repo, no types
import { vendoredSet } from '../../../lib/foundation.mjs';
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
    expect(ratio(TECH.lineStrong, TECH.canvas)).toBeGreaterThanOrEqual(3); // notification and rule lines are UI components (1.4.11)
  });
  it('day side tokens equal TECH.day (cream and tint bands)', () => {
    expect(token('ink')).toBe(TECH.day.ink);
    expect(token('ink-muted')).toBe(TECH.day.inkMuted);
    expect(token('hair')).toBe(TECH.day.hair);
    expect(token('tint')).toBe(TECH.day.tint);
    expect(token('soft')).toBe(TECH.soft);
    expect(ratio(TECH.day.inkMuted, TECH.day.tint)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(TECH.soft, TECH.canvas)).toBeGreaterThanOrEqual(12);
  });
  it('motion tokens equal TECH.motion and the brass light equals TECH.light (.12 / .04)', () => {
    expect(token('step')).toBe(`${TECH.motion.step}s`);
    expect(token('delay')).toBe(`${TECH.motion.delay}s`);
    expect(token('stagger')).toBe(`${TECH.motion.stagger}s`);
    expect(token('snap')).toBe(`${TECH.motion.snapPx}px`);
    expect(token('ease')).toBe(TECH.motion.ease);
    expect(token('ease-calm')).toBe(TECH.motion.easeCalm);
    const [a, b] = TECH.light.alpha;
    expect(css).toContain(`radial-gradient(closest-side, rgb(${TECH.light.rgb} / ${a}), rgb(${TECH.light.rgb} / ${b}) ${TECH.light.stops[1]}%, transparent ${TECH.light.stops[2]}%)`);
    expect(css.match(/radial-gradient\(/g)).toHaveLength(1); // one brass light per page, nothing else glows
  });
  it('one notification after the other: each stands alone for at least 2.5s, ends on the last one, never loops', () => {
    const { beat, enter } = TECH.notices;
    expect(beat - enter).toBeGreaterThanOrEqual(2.5);
    expect(css).toContain(`animation-delay: calc(var(--i, 0) * ${beat}s)`);
    expect(css).toContain(`animation-name: ebda-notice-in; animation-duration: ${enter}s`);
    const frames = (name: string) => new RegExp(`@keyframes ${name} \\{((?:[^{}]|\\{[^{}]*\\})*)\\}`).exec(css)![1]!;
    const seconds = (name: string) => Number(new RegExp(`animation-name: ${name}; animation-duration: ([\\d.]+)s`).exec(css)![1]);
    // the old one stays solid until the next one has fully covered it, then it is gone
    expect(seconds('ebda-notice-rest')).toBeCloseTo(beat + enter, 2);
    const rest = frames('ebda-notice-rest');
    const [, from] = /([\d.]+)%, [\d.]+% \{ opacity: 1; transform: none; \}/.exec(rest)!;
    expect((Number(from) / 100) * seconds('ebda-notice-rest')).toBeCloseTo(enter, 1);
    expect(rest).toMatch(/100% \{ opacity: 0; transform: none; \}/);
    expect(css).not.toContain('infinite');
    // without script or with reduced motion only the last one shows; all share one cell, so nothing shifts
    expect(css).toContain('.ebda-notices > li:not(:last-child) { opacity: 0; }');
    expect(css).toContain('.ebda-notices > li { grid-area: 1 / 1;');
  });
  it('the notification is one light banner with readable text, also over black', () => {
    expect(css).toContain('.ebda-notice, .ebda-events li {');
    expect(css).toContain(`color: ${TECH.events.ink}; box-shadow`);
    expect(css).toContain(`margin: 0; color: ${TECH.events.muted}`);
    const overBlack = TECH.events.bg; // solid, nothing shows through
    expect(ratio(TECH.events.ink, overBlack)).toBeGreaterThanOrEqual(7);
    expect(ratio(TECH.events.muted, overBlack)).toBeGreaterThanOrEqual(4.5);
  });
  it('a notification never fades or scales while another is readable: movement only, solid, clipped at the top (no see-through)', () => {
    const block = (name: string) => new RegExp(`@keyframes ${name} \\{((?:[^{}]|\\{[^{}]*\\})*)\\}`).exec(css)![1]!;
    for (const name of ['ebda-notice-in', 'ebda-notice-rest']) {
      expect(block(name)).not.toMatch(/scale\(/);
      // no opacity value between 0 and 1 in any frame
      for (const m of block(name).matchAll(/opacity:\s*([\d.]+)/g)) expect(['0', '1']).toContain(m[1]);
    }
    // the incoming one is never made see-through: no opacity at all in its keyframes
    expect(block('ebda-notice-in')).not.toContain('opacity');
    expect(css).not.toContain('ebda-notice-hush');
    expect(css).toMatch(/\.ebda-notices \{[^}]*clip-path: inset\(0 /);
    expect(TECH.events.bg).toMatch(/^#[0-9A-Fa-f]{6}$/);
    expect(css).not.toMatch(/\.ebda-notice, \.ebda-events li \{[^}]*rgb\(250 250 250 \//);
  });
  it('notifications around the hero: three, 232px, 18px from the product, tops 16 / 44 / 70', () => {
    expect(css).toContain(`inline-size: ${TECH.events.widthPx}px; --ebda-gap: ${TECH.events.gapPx}px`);
    // never outside the visual: each side is clamped to its own edge
    expect(css).toContain(`left: max(0px, calc(50% - var(--ebda-pw) / 2 - var(--ebda-gap) - ${TECH.events.widthPx}px))`);
    expect(css).toContain(`left: min(calc(100% - ${TECH.events.widthPx}px), calc(50% + var(--ebda-pw) / 2 + var(--ebda-gap)))`);
    TECH.events.tops.forEach((t, i) => expect(css).toContain(`.ebda-events li:nth-child(${i + 1}) { top: ${t}%; }`));
    expect(css).not.toContain('.ebda-events li:nth-child(4)');
    expect(css).toContain(`background: ${TECH.events.bg}`);
  });
  it('what the approved pages removed is gone: silver ring, connector lines and dots, AI console, the 4th chip', () => {
    expect(css).not.toMatch(/ebda-hero-visual::after|ebda-console|ebda-ev-line|data-ev|ebda-events li::after|ebda-events b::before|169 177 175/);
  });
  it('the product screen is a light surface on night (TECH.screen) and carries no shadow or glow', () => {
    const t = (n: string) => new RegExp(`--ebda-screen-${n}:\\s*([^;]+);`).exec(css)?.[1]?.trim();
    expect(t('ink')).toBe(TECH.screen.ink);
    expect(t('muted')).toBe(TECH.screen.muted);
    expect(t('line')).toBe(TECH.screen.line);
    expect(t('soft')).toBe(TECH.screen.soft);
    expect(css).toContain(`border-radius: ${TECH.screen.radiusPx}px; background: #FFF`);
    expect(ratio(TECH.screen.ink, '#FFFFFF')).toBeGreaterThanOrEqual(15);
    expect(ratio(TECH.screen.muted, '#FFFFFF')).toBeGreaterThanOrEqual(4.5);
    const screen = css.slice(css.indexOf('.ebda-screen {'), css.indexOf('/* ---------- header night state'));
    expect(screen).not.toMatch(/box-shadow|gradient|filter/);
  });
  it('headline sizes equal TECH.type (home hero, very large type hero, section headings)', () => {
    expect(css).toContain(`font-size: ${TECH.type.hero}; line-height: 1.12`);
    expect(css).toContain(`font-size: ${TECH.type.heroType}; line-height: 1.04`);
    expect(css).toContain(`font-size: ${TECH.type.heroTypeAr}; line-height: ${TECH.type.heroTypeArLeading}`);
    expect(TECH.type.heroTypeArLeading).toBe(1.24);
    expect(css).toContain(`font-size: ${TECH.type.section}; font-weight: 600`);
    expect(css).toContain(`font-size: ${TECH.type.sectionLarge}; line-height: 1.35`);
  });
  it('ruled list: 5fr / 7fr rows, rule above, hairline below, result 56ch, example muted, one column on phones', () => {
    expect(css).toContain('grid-template-columns: minmax(0, 5fr) minmax(0, 7fr)');
    expect(css).toContain('border-block-start: 1px solid currentColor');
    expect(css).toContain('.ebda-rules > li .ebda-rules-ex { margin-block-start: 4px; color: var(--ebda-tech-ink-muted); }');
    expect(css).toContain('max-inline-size: 56ch');
    expect(css).toContain('@media (max-width: 800px) { .ebda-rules > li { grid-template-columns: minmax(0, 1fr); } }');
  });
  it('the sync step vendors tech.css and tech.ts into a product (and not the test)', () => {
    const rels = (vendoredSet() as [string, string][]).map(([rel]) => rel);
    expect(rels).toContain('tech.css');
    expect(rels).toContain('tech.ts');
    expect(rels).not.toContain('tech.test.ts');
  });
  it('every animation and transition sits under prefers-reduced-motion: no-preference (reduced motion = finished state)', () => {
    const outside = css.replace(/@media \(prefers-reduced-motion: no-preference\) \{(?:[^{}]|\{(?:[^{}]|\{[^{}]*\})*\})*\}/g, '');
    expect(outside).not.toMatch(/(?<![\w-])animation(?:-name)?\s*:|(?<![\w-])transition\s*:/);
    expect(css).toContain('@media (prefers-reduced-motion: no-preference)');
  });
  it('motion is transform and opacity only (no layout properties in keyframes)', () => {
    for (const k of css.match(/@keyframes[^{]+\{(?:[^{}]|\{[^{}]*\})*\}/g) ?? []) expect(k).not.toMatch(/\b(?:width|height|top|left|right|margin|padding|inline-size|block-size)\s*:/);
  });
  it('RTL: sides are logical except the notification positions (left/right are the screen sides of the product, mirrored by data-side in markup)', () => {
    expect(css).not.toMatch(/text-align:\s*(?:left|right)/);
    expect(css).toContain('border-block-end: 1px solid var(--ebda-tech-line)');
  });
  it('the night tokens are defined on every piece that uses them, including the hero and the strip', () => {
    const holders = css.slice(css.indexOf('/* ---------- tokens'), css.indexOf('--ebda-tech-canvas'));
    for (const sel of ['.ebda-tech', '.ebda-header', '.ebda-hero-night', '.ebda-strip', '.ebda-sec', '.ebda-sec-large', '.ebda-rules', '.ebda-band-cream', '.ebda-band-tint']) expect(holders).toContain(`${sel},`.replace(/,$/, '')); // each selector sits in the one token rule
    expect(holders).toMatch(/\.ebda-hero-night, \.ebda-strip,/);
  });
  it('the header takes its easing from a token: --ebda-tech-header-ease, home easing by default, calm on .ebda-header-calm', () => {
    expect(css).toContain('.ebda-header { transition: background-color 0.25s var(--ebda-tech-header-ease, var(--ebda-tech-ease)), border-color 0.25s var(--ebda-tech-header-ease, var(--ebda-tech-ease)); }');
    expect(css).toContain('.ebda-header.ebda-header-calm { --ebda-tech-header-ease: var(--ebda-tech-ease-calm); }');
    expect(css).not.toMatch(/\.ebda-header\s*\{[^}]*cubic-bezier/);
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
