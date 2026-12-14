import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { EBDA } from './brand';
import { CONTROL, Z, FLUID, FONT, INFO, MOTION, RADIUS, ROLES, TOKENS, TYPE, fontFaceCss, surfaceCss, hueSat, isOrange } from './tokens';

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
  it('UIUX F2: info is steel; tokens.css equals INFO; ink on the 10% tint passes 4.5:1 light and dark', () => {
    const v = (n: string) => new RegExp(`--ebda-${n}:\\s*(#[0-9A-Fa-f]{6})`).exec(css)?.[1];
    expect(v('info')).toBe(INFO.solid);
    expect(v('info-ink')).toBe(INFO.ink);
    expect(v('info-dark')).toBe(INFO.dark.solid);
    expect(v('info-ink-dark')).toBe(INFO.dark.ink);
    expect(css).toContain(`--ebda-info-tint: color-mix(in srgb, var(--ebda-info) ${INFO.tintAlpha * 100}%, transparent);`);
    const rgb = (h: string) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
    const over = (solid: string, ground: string) => rgb(solid).map((c, i) => Math.round(c * INFO.tintAlpha + rgb(ground)[i]! * (1 - INFO.tintAlpha)));
    const lum = (c: number[]) => { const l = c.map((x) => x / 255).map((x) => (x <= 0.03928 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4)); return 0.2126 * l[0]! + 0.7152 * l[1]! + 0.0722 * l[2]!; };
    const ratio = (a: number[], b: number[]) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x! + 0.05) / (y! + 0.05); };
    expect(ratio(rgb(INFO.ink), over(INFO.solid, TOKENS.cream))).toBeGreaterThanOrEqual(7.7); // measured 7.76
    expect(ratio(rgb(INFO.ink), over(INFO.solid, '#FFFFFF'))).toBeGreaterThanOrEqual(4.5); // measured 8.20
    expect(ratio(rgb(INFO.dark.ink), over(INFO.dark.solid, TOKENS.night))).toBeGreaterThanOrEqual(4.5); // measured 11.12
    for (const h of [INFO.solid, INFO.ink, INFO.dark.solid, INFO.dark.ink]) {
      const { hue, sat } = hueSat(h);
      expect(hue >= 190 && hue <= 230 && sat < 0.3, h).toBe(true); // steel: desaturated blue-grey, nowhere near a saturated blue
    }
  });
  it('the font stack leads with Plex and fontFaceCss is one block for 400/500/600', () => {
    expect(FONT.stack.startsWith('"IBM Plex Sans Arabic", "IBM Plex Sans"')).toBe(true);
    const f = fontFaceCss('/fonts');
    expect(f.match(/@font-face/g)).toHaveLength(6);
    expect(f).toContain('url("/fonts/ibm-plex-sans-arabic-arabic-500-normal.woff2")');
    expect(f).toContain('font-display:swap');
  });
  it('surfaceCss: one string whose colours equal tokens.css, with the font block and the Arabic reset (SURFACE-CSS-1)', async () => {
    const out = surfaceCss('/fonts');
    const declared = [...out.matchAll(/--ebda-([a-z-]+):(#[0-9A-Fa-f]{6});/g)];
    expect(declared.length).toBeGreaterThanOrEqual(17);
    for (const m of declared) expect(cssVar(m[1] === 'cream-app' ? 'cream' : m[1]!), m[1]).toBe(m[2]); // every colour role equals tokens.css
    expect(out).toContain('--ebda-font-ui:"IBM Plex Sans Arabic", "IBM Plex Sans"');
    expect(out.match(/@font-face/g)).toHaveLength(6);
    const { arabicSpacingIssues, fontFamilyIssues, orangeIssues } = await import('./design-guards');
    expect(arabicSpacingIssues(out)).toEqual([]);
    expect(fontFamilyIssues(out)).toEqual([]);
    expect(orangeIssues(out)).toEqual([]);
    expect(out).toMatch(/html:lang\(ar\)[^{]*\{letter-spacing:0\}/);
  });
  it('components.css has no banned backgrounds or Arabic spacing', async () => {
    const { cssIssues, arabicSpacingIssues } = await import('./design-guards');
    const cc = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
    expect(cssIssues(cc)).toEqual([]);
    expect(arabicSpacingIssues(cc + css)).toEqual([]);
  });
});

describe('fluid sizing (FLUID-SIZING-1)', () => {
  const fluidVar = (name: string) => new RegExp(`--ebda-fluid-${name}:\\s*([^;]+);`).exec(css)?.[1]?.trim();
  const clampArgs = (v: string) => /^clamp\((.+)\)$/.exec(v)![1]!.split(',').map((x) => x.trim());
  const rem = (v: string) => Number(/^([\d.]+)rem$/.exec(v)![1]);
  const all = [...Object.entries(FLUID.text), ...Object.entries(FLUID.space)];
  it('tokens.css equals tokens.ts', () => {
    const kebab = (k: string) => k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`);
    for (const [k, v] of Object.entries(FLUID.text)) expect(fluidVar(`text-${kebab(k)}`), k).toBe(v);
    for (const [k, v] of Object.entries(FLUID.space)) expect(fluidVar(kebab(k) === 'card-pad' ? 'card-pad' : kebab(k)), k).toBe(v);
    expect(/--ebda-page-reading:\s*56rem/.test(css)).toBe(true);
    expect(/--ebda-page-full:\s*none/.test(css)).toBe(true);
  });
  it('every clamp has rem bounds and a rem term: zoom works, never pure vw', () => {
    for (const [k, v] of all.filter(([, v]) => v.startsWith('clamp('))) {
      const [min, mid, max] = clampArgs(v);
      expect(min, k).toMatch(/^[\d.]+rem$/);
      expect(max, k).toMatch(/^[\d.]+rem$/);
      expect(mid, k).toMatch(/^[\d.]+rem \+ [\d.]+vw$/);
      expect(rem(min!), k).toBeLessThan(rem(max!));
    }
  });
  it('the fluid minimum equals the fixed token (phones unchanged), the maximum stays within 1.7x', () => {
    const fixed: Record<string, number> = { ui: TYPE.ui.px, body: TYPE.body.px, titleSm: TYPE.titleSm.px, title: TYPE.title.px, kpi: TYPE.kpi.px, display: TYPE.display.px };
    for (const [k, px] of Object.entries(fixed)) {
      const [min, , max] = clampArgs(FLUID.text[k as keyof typeof FLUID.text]);
      expect(rem(min!) * 16, k).toBe(px);
      expect(rem(max!) * 16, k).toBeLessThanOrEqual(px * 1.7);
    }
    expect(rem(FLUID.text.caption) * 16).toBe(TYPE.caption.px);
  });
  it('tap targets and sidebar stay fixed px', () => {
    expect(CONTROL.md).toBe(44);
    expect(CONTROL.lg).toBe(48);
    expect(/--ebda-control-height:\s*44px/.test(css)).toBe(true);
  });
  it('LAYER-SCALE-1: tokens.css layer scale equals Z, modal-top sits above modal and cookie bar and below toast, no gaps in order', () => {
    const layer = (n: string) => Number(new RegExp(`--ebda-layer-${n}:\\s*(\\d+);`).exec(css)?.[1]);
    const map = { sticky: 'sticky', header: 'header', 'bottom-bar': 'bottomBar', drawer: 'drawer', modal: 'modal', 'cookie-bar': 'cookieBar', 'modal-top': 'modalTop', toast: 'toast' } as const;
    for (const [cssName, key] of Object.entries(map)) expect(layer(cssName), cssName).toBe(Z[key]);
    expect(Z.modalTop).toBeGreaterThan(Z.modal);
    expect(Z.modalTop).toBeGreaterThan(Z.cookieBar);
    expect(Z.modalTop).toBeLessThan(Z.toast);
    const order = Object.values(Z);
    expect([...order].sort((a, b) => a - b)).toEqual(order);
    expect(new Set(order).size).toBe(order.length);
    expect(css).toContain('--ebda-cookie-bar-z: var(--ebda-layer-cookie-bar);');
  });
});
