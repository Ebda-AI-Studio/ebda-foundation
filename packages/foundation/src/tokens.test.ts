import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { EBDA } from './brand';
import { CONTROL, FONT, MOTION, RADIUS, ROLES, TOKENS, TYPE, fontFaceCss, isOrange } from './tokens';

const css = readFileSync(new URL('./tokens.css', import.meta.url), 'utf8');
const cssVar = (name: string) => new RegExp(`--ebda-${name}:\\s*(#[0-9A-Fa-f]{6})`).exec(css)?.[1];

describe('tokens', () => {
  it('tokens.css equals tokens.ts and the brand colours', () => {
    expect(cssVar('night')).toBe(TOKENS.night);
    expect(cssVar('gold')).toBe(TOKENS.gold);
    expect(cssVar('lift')).toBe(TOKENS.lift);
    expect(cssVar('cream')).toBe(TOKENS.cream);
    expect(EBDA.colors).toEqual({
      night: TOKENS.night,
      gold: TOKENS.gold,
      lift: TOKENS.lift,
    });
  });
  it('no orange hue in any colour token', () => {
    for (const hex of css.match(/#[0-9A-Fa-f]{6}/g) ?? []) expect(isOrange(hex), hex).toBe(false);
    for (const hex of Object.values(TOKENS).filter((v) => v.startsWith('#'))) expect(isOrange(hex)).toBe(false);
  });
  it('the orange detector detects orange', () => {
    expect(isOrange('#FF6E01')).toBe(true);
  });
  it('design language v1: the CSS variables equal the TS tokens and the font is one family', () => {
    const px = (name: string) => Number(new RegExp(`--ebda-${name}:\\s*(\\d+)(?:px|ms)`).exec(css)?.[1]);
    expect(px('text-caption')).toBe(TYPE.caption.px);
    expect(px('text-ui')).toBe(TYPE.ui.px);
    expect(px('text-body')).toBe(TYPE.body.px);
    expect(px('text-title-sm')).toBe(TYPE.titleSm.px);
    expect(px('text-title')).toBe(TYPE.title.px);
    expect(px('text-kpi')).toBe(TYPE.kpi.px);
    expect(px('text-display')).toBe(TYPE.display.px);
    expect(px('radius-control')).toBe(RADIUS.control);
    expect(px('radius-surface')).toBe(RADIUS.surface);
    expect(px('control-sm')).toBe(CONTROL.sm);
    expect(px('control-md')).toBe(CONTROL.md);
    expect(px('control-lg')).toBe(CONTROL.lg);
    expect(px('dur-fast')).toBe(MOTION.fast);
    expect(css).toContain(`--ebda-font-ui: ${FONT.stack};`);
    expect(css).toContain('--ebda-font-headline: var(--ebda-font-ui);');
    expect(css).not.toMatch(/Playfair|Inter\b/);
  });
  it('Arabic leading is at least 1.6x the size at body sizes and Latin leading never beats it', () => {
    for (const t of Object.values(TYPE)) expect(t.leading[1]).toBeGreaterThanOrEqual(t.leading[0]);
    for (const k of ['ui', 'body'] as const) expect(TYPE[k].leading[1] / TYPE[k].px).toBeGreaterThanOrEqual(1.7);
  });
  it('v2.1 roles: tokens.css equals ROLES, contrast passes, brand colours unchanged', () => {
    const v = (n: string) => new RegExp(`--ebda-${n}:\\s*(#[0-9A-Fa-f]{6})`).exec(css)?.[1];
    expect(v('night-surface')).toBe(ROLES.night.surface);
    expect(v('night-line')).toBe(ROLES.night.line);
    expect(v('night-text')).toBe(ROLES.night.text);
    expect(v('night-muted')).toBe(ROLES.night.muted);
    expect(v('cream-ink')).toBe(ROLES.cream.ink);
    expect(v('cream-line')).toBe(ROLES.cream.line);
    expect(v('cream-line-strong')).toBe(ROLES.cream.lineStrong);
    expect(v('cream-muted')).toBe(ROLES.cream.muted);
    expect(css).toContain('--ebda-cream-app: var(--ebda-cream);');
    expect(css).toContain(`--ebda-control-height: ${CONTROL.height}px;`);
    expect(css).toContain(`--ebda-control-radius: ${CONTROL.radius}px;`);
    expect([TOKENS.night, TOKENS.gold, TOKENS.lift, TOKENS.cream]).toEqual(['#0A0B0C', '#B08D57', '#CBA873', '#FAF8F3']);
    const lum = (h: string) => { const c = [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16) / 255).map((x) => (x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4)); return 0.2126 * c[0]! + 0.7152 * c[1]! + 0.0722 * c[2]!; };
    const ratio = (a: string, b: string) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x! + 0.05) / (y! + 0.05); };
    expect(ratio(ROLES.night.text, ROLES.night.surface)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(ROLES.night.muted, ROLES.night.surface)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(ROLES.cream.ink, ROLES.cream.ground)).toBeGreaterThanOrEqual(4.5);
    expect(ratio(ROLES.cream.muted, ROLES.cream.ground)).toBeGreaterThanOrEqual(4.5);
  });
  it('the font stack leads with Plex and fontFaceCss is one block for 400/500/600', () => {
    expect(FONT.stack.startsWith('"IBM Plex Sans Arabic", "IBM Plex Sans"')).toBe(true);
    const f = fontFaceCss('/fonts');
    expect(f.match(/@font-face/g)).toHaveLength(6);
    expect(f).toContain('url("/fonts/ibm-plex-sans-arabic-arabic-500-normal.woff2")');
    expect(f).toContain('font-display:swap');
  });
  it('components.css has no banned backgrounds or Arabic spacing', async () => {
    const { cssIssues, arabicSpacingIssues } = await import('./design-guards');
    const cc = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
    expect(cssIssues(cc)).toEqual([]);
    expect(arabicSpacingIssues(cc + css)).toEqual([]);
  });
});

describe('design language v2.2 metal roles', () => {
  it('brass and silver are aliases of existing values, the hairline is derived (no new colour literal)', () => {
    expect(/--ebda-silver:\s*var\(--ebda-night-muted\)/.test(css)).toBe(true);
    expect(/--ebda-brass:\s*var\(--ebda-gold\)/.test(css)).toBe(true);
    expect(/--ebda-brass-hairline:\s*color-mix\(in srgb, var\(--ebda-gold\) 45%, var\(--ebda-night\)\)/.test(css)).toBe(true);
  });
});
