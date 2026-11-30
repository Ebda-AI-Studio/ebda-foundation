import { readFileSync, readdirSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { arabicSpacingIssues, cssIssues, linkIssues, logoParityIssues, ornamentIssues, sha256 } from './design-guards';
import { BRAND_ASSET_SHA256 } from './brand-assets';
import { SOCIAL_ICONS, socialLinksHtml } from './social-icons';
import { cookieBarHtml } from './cookie-bar';
import { EBDA } from './brand';

const brandDir = new URL('../assets/brand/', import.meta.url);

describe('banned backgrounds (cssIssues)', () => {
  it('flags grids, glows, glass, orbs and gradient text', () => {
    expect(cssIssues('.a{background:repeating-linear-gradient(0deg,#000 0 1px,transparent 1px 40px)}').map((i) => i.rule)).toEqual(['bg-grid']);
    expect(cssIssues('.hero{background:radial-gradient(circle at 50% 0,#B08D57,transparent)}').map((i) => i.rule)).toEqual(['bg-glow']);
    expect(cssIssues('.card{backdrop-filter:blur(12px)}').map((i) => i.rule)).toEqual(['glass']);
    expect(cssIssues('.orb{filter:blur(80px)}').map((i) => i.rule)).toEqual(['orb']);
    expect(cssIssues('h1{background-clip:text}').map((i) => i.rule)).toEqual(['gradient-text']);
    expect(cssIssues('.g{background-image:linear-gradient(#eee 1px,transparent 1px),linear-gradient(90deg,#eee 1px,transparent 1px);\n background-size:24px 24px}').map((i) => i.rule)).toEqual(['bg-grid']);
  });
  it('plain CSS passes, a single linear-gradient fade passes', () => {
    expect(cssIssues('.a{background:var(--ebda-cream);border:1px solid var(--ebda-cream-line)}\n.b{background:linear-gradient(#fff,transparent)}')).toEqual([]);
  });
  it('the allow-list needs a reason, same line or line above', () => {
    expect(cssIssues('/* design-allow: bg-glow - product screenshot mask */\n.a{background:radial-gradient(#000,#fff)}')).toEqual([]);
    expect(cssIssues('.a{background:radial-gradient(#000,#fff)} /* design-allow: bg-glow - ok */')).toEqual([]);
    expect(cssIssues('/* design-allow: bg-glow */\n.a{background:radial-gradient(#000,#fff)}')).toHaveLength(1);
  });
});

describe('Arabic letter-spacing', () => {
  it('flags the accounts h1 bug and any ar-scoped spacing', () => {
    expect(arabicSpacingIssues('h1{letter-spacing:-0.256px}')).toHaveLength(1);
    expect(arabicSpacingIssues(':lang(ar) h1{letter-spacing:-0.02em}')).toHaveLength(1);
    expect(arabicSpacingIssues('html[lang=ar] .eyebrow{letter-spacing:0.08em}')).toHaveLength(1);
  });
  it('allows Latin-scoped tracking, an ar reset, and zero', () => {
    expect(arabicSpacingIssues(':lang(en) h1{letter-spacing:-0.02em}')).toEqual([]);
    expect(arabicSpacingIssues('h1{letter-spacing:-0.02em}\nhtml[lang=ar] h1{letter-spacing:0}')).toEqual([]);
    expect(arabicSpacingIssues(':lang(ar) h1{letter-spacing:normal}')).toEqual([]);
    expect(arabicSpacingIssues('.btn{letter-spacing:0.01em}')).toEqual([]);
  });
});

describe('ornament ban (BRAND-TECH-1)', () => {
  it('flags ornament asset names and references', () => {
    expect(ornamentIssues({ 'public/girih-tile.svg': '' })).toHaveLength(1);
    expect(ornamentIssues({ 'a.css': 'footer{background:url(/tess.svg)}' })).toHaveLength(1);
    expect(ornamentIssues({ 'a.css': '.medal{display:block}' })).toHaveLength(1);
    expect(ornamentIssues({ 'a.html': '<img src="/arabesque-divider.svg">' })).toHaveLength(1);
  });
  it('clean files pass, Arabic text is not ornament', () => {
    expect(ornamentIssues({ 'a.css': '.hero{color:red}', 'b.html': '<p>ابدأ ستور</p><p>Olympic medal count</p>' })).toEqual([]);
  });
});

describe('logo parity (LOGO-KEEP-1)', () => {
  it('BRAND_ASSET_SHA256 equals assets/brand/*.svg exactly', () => {
    const files = readdirSync(brandDir).filter((f) => f.endsWith('.svg')).sort();
    expect(Object.keys(BRAND_ASSET_SHA256).sort()).toEqual(files);
    for (const f of files) expect(BRAND_ASSET_SHA256[f as keyof typeof BRAND_ASSET_SHA256], f).toBe(sha256(readFileSync(new URL(f, brandDir))));
  });
  it('a modified or missing product logo fails, an identical one passes', () => {
    const real = readFileSync(new URL('03d-symbol-gold.svg', brandDir));
    const map = { 'public/logo.svg': '03d-symbol-gold.svg' };
    expect(logoParityIssues(map, () => real)).toEqual([]);
    expect(logoParityIssues(map, () => Buffer.from('<svg/>'))).toHaveLength(1);
    expect(logoParityIssues(map, () => undefined)).toHaveLength(1);
    expect(logoParityIssues({ 'x.svg': 'nope.svg' }, () => real)).toHaveLength(1);
  });
});

describe('links', () => {
  it('flags dead, admin and coming-soon links', () => {
    expect(linkIssues('<a href="#">x</a><a href="">y</a><a href="https://admin.ebda.app/">z</a><a href="/crm">c</a>', ['/crm']).map((i) => i.text.split(':')[0])).toEqual(['dead link', 'dead link', 'admin/app link on a public page', 'coming-soon linked as live']);
    expect(linkIssues('<a href="/store">ok</a>')).toEqual([]);
  });
});

describe('social icons + cookie bar', () => {
  it('every Ebda account has a real icon with an official colour and an accessible 44px chip', () => {
    for (const a of EBDA.social.accounts) expect(SOCIAL_ICONS[a.id as keyof typeof SOCIAL_ICONS], a.id).toBeTruthy();
    for (const i of Object.values(SOCIAL_ICONS)) { expect(i.hex).toMatch(/^#[0-9A-F]{6}$/); expect(i.path.length).toBeGreaterThan(100); }
    const html = socialLinksHtml(EBDA.social.accounts);
    expect(html.match(/aria-label=/g)).toHaveLength(EBDA.social.accounts.length + 1);
    expect(html).toContain('fill="#25D366"');
  });
  it('the cookie bar refuses a dead policy link and escapes text', () => {
    const o = { text: 'a<b', policyLabel: 'p', policyHref: '/privacy', accept: 'y', reject: 'n' };
    expect(cookieBarHtml(o)).toContain('a&lt;b');
    expect(() => cookieBarHtml({ ...o, policyHref: '#' })).toThrow();
  });
});

import { journeyHtml } from './cookie-bar';
describe('system journey', () => {
  it('is an ol with real text, aria-hidden lines, 4-5 steps', () => {
    const steps = (n: number) => Array.from({ length: n }, (_, i) => ({ icon: '<svg/>', text: `خطوة ${i}`, state: 'تم' }));
    const h = journeyHtml(steps(4), 'x');
    expect(h.startsWith('<ol class="ebda-journey"')).toBe(true);
    expect(h.match(/<li /g)).toHaveLength(4);
    expect(h.match(/aria-hidden="true"/g)).toHaveLength(3);
    expect(() => journeyHtml(steps(3), 'x')).toThrow();
    expect(() => journeyHtml(steps(6), 'x')).toThrow();
  });
});
