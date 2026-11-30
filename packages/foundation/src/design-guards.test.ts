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
    expect(html).toContain('fill="#000000"');
    expect(html).not.toContain('ebda-social-chip');
    expect(socialLinksHtml(EBDA.social.accounts, 'night')).toContain('fill="#FFFFFF"');
    expect(() => socialLinksHtml([EBDA.social.accounts[0], EBDA.social.accounts[0]])).toThrow();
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
    const steps = (n: number) => Array.from({ length: n }, (_, i) => ({ text: `خطوة ${i}`, state: 'تم' }));
    const h = journeyHtml(steps(4), 'x');
    expect(h.startsWith('<ol class="ebda-journey"')).toBe(true);
    expect(h.match(/<li /g)).toHaveLength(4);
    expect(h.match(/ebda-journey-line/g)).toHaveLength(3);
    expect(h.match(/ebda-journey-dot/g)).toHaveLength(4);
    expect(h).not.toContain('<svg');
    expect(() => journeyHtml(steps(3), 'x')).toThrow();
    expect(() => journeyHtml(steps(6), 'x')).toThrow();
  });
});

import { compareTableHtml, factStripHtml, listRowsHtml, stickyCtaHtml, verdictHtml } from './marketing';
describe('marketing sections', () => {
  it('fact strip takes exactly 3, plain-text fact has no numeral', () => {
    const h = factStripHtml([{ value: '0%', label: 'عمولة' }, { value: '14', label: 'يوم ببلاش' }, { label: 'دفع وشحن مصري' }]);
    expect(h).toContain('<dt>0%</dt>');
    expect(h).toContain('<dt data-plain>دفع وشحن مصري</dt>');
    expect(() => factStripHtml([{ label: 'a' }])).toThrow();
  });
  it('rows: links must be real, coming-soon never links', () => {
    expect(listRowsHtml([{ title: 'Store', href: '/store' }, { title: 'CRM', soon: true }])).toContain('data-soon');
    expect(() => listRowsHtml([{ title: 'x', href: '#' }])).toThrow();
    expect(() => listRowsHtml([{ title: 'x', href: '/crm', soon: true }])).toThrow();
  });
  it('verdict rules the Ebda card; compare table marks Ebda and dates every row', () => {
    expect(verdictHtml({ ebda: { title: 'a', text: 'b' }, other: { title: 'c', text: 'd' } })).toContain('<div data-ebda>');
    const t = compareTableHtml({ caption: 'c', ebdaName: 'Ebda', otherName: 'Zid', topicLabel: 't', updatedLabel: 'آخر تحديث', rows: [{ topic: 'x', ebda: '0%', other: '1%', updated: '2026-11-30', source: { label: 'zid.sa', href: 'https://zid.sa/pricing' } }, { topic: 'y', ebda: 'a', other: 'b', updated: '2026-11-30' }] });
    expect(t).toContain('<th scope="col" data-ebda>');
    expect(t.match(/<time datetime="2026-11-30">/g)).toHaveLength(2);
    expect(t.match(/rel="noopener"/g)).toHaveLength(1);
    expect(() => compareTableHtml({ caption: 'c', ebdaName: 'E', otherName: 'Z', topicLabel: 't', updatedLabel: 'u', rows: [{ topic: 'x', ebda: 'a', other: 'b', updated: 'yesterday' }] })).toThrow();
    expect(() => stickyCtaHtml({ label: 'x', href: '#' })).toThrow();
    expect(stickyCtaHtml({ label: 'x', href: '/signup' })).toContain('data-show="false"');
  });
});

import { cookieBarIssues, demoRasterIssues } from './design-guards';
describe('demo rasters + cookie bar geometry', () => {
  it('flags demo-store screenshots, passes logos and vectors', () => {
    expect(demoRasterIssues('<img src="/shots/souq-hero.webp">')).toHaveLength(1);
    expect(demoRasterIssues('<img srcset="https://storedemo1.ebda.app/a.png 2x">')).toHaveLength(1);
    expect(demoRasterIssues('.a{background:url(/demo/dahab.jpg)}')).toHaveLength(1);
    expect(demoRasterIssues('<img src="/logos/instapay.svg"><img src="/logos/bosta.png">')).toEqual([]);
    expect(demoRasterIssues('<!-- design-allow: demo-raster - help article, not marketing -->\n<img src="/shots/x.png">')).toEqual([]);
  });
  it('cookie bar geometry', () => {
    expect(cookieBarIssues({ top: 828, bottom: 900, left: 0, right: 1440, height: 72 }, { width: 1440, height: 900 })).toEqual([]);
    expect(cookieBarIssues({ top: 800, bottom: 900, left: 0, right: 1440, height: 100 }, { width: 1440, height: 900 })).toHaveLength(1);
    expect(cookieBarIssues({ top: 400, bottom: 500, left: 400, right: 1000, height: 100 }, { width: 1440, height: 900 }).length).toBeGreaterThanOrEqual(3);
    expect(cookieBarIssues({ top: 760, bottom: 844, left: 0, right: 390, height: 84 }, { width: 390, height: 844 })).toEqual([]);
  });
});

import { productPanelHtml, orderTicketHtml, chatExchangeHtml } from './product-panel';
describe('product panel', () => {
  const live = orderTicketHtml({ label: 'x', number: '#1042', items: [{ name: 'a', qty: '1' }], total: 't', state: 's' });
  const caps = [{ icon: 'template', text: 'a' }, { icon: 'payment', text: 'b' }, { icon: 'sparkle', text: 'c' }] as const;
  it('is HTML/CSS only: no img, exactly 3 capability lines, real CTA', () => {
    const h = productPanelHtml({ name: 'n', promise: 'p', capabilities: caps, live, cta: { label: 'go', href: '/store' } });
    expect(h).not.toMatch(/<img|<picture|url\(/);
    expect(h.match(/<li><svg/g)).toHaveLength(3);
    expect(() => productPanelHtml({ name: 'n', promise: 'p', capabilities: caps.slice(0, 2), live, cta: { label: 'go', href: '/x' } })).toThrow();
    expect(() => productPanelHtml({ name: 'n', promise: 'p', capabilities: caps, live, cta: { label: 'go', href: '#' } })).toThrow();
  });
  it('escapes chat text', () => {
    expect(chatExchangeHtml({ label: 'l', customer: '<b>', ai: 'a', aiTag: 't' })).toContain('&lt;b&gt;');
  });
});

import { heroGroundIssues, nestedBoxIssues } from './design-guards';
describe('v2.2 nested-box guard', () => {
  it('the shipped components.css has no box inside the journey or a product panel', () => {
    expect(nestedBoxIssues(readFileSync(new URL('./components.css', import.meta.url), 'utf8'))).toEqual([]);
  });
  it('detects the old v2.1 journey card, a ticket pill and chat bubbles', () => {
    expect(nestedBoxIssues('.ebda-journey > li { padding: 16px; background: #fff; border: 1px solid #ddd; border-radius: 14px; }').map((i) => i.rule)).toEqual(['nested-box', 'nested-box', 'nested-box']);
    expect(nestedBoxIssues('.ebda-ticket [data-state] { border: 1px solid gold; border-radius: 999px; }')).toHaveLength(2);
    expect(nestedBoxIssues('.ebda-chat-out { background: #121415; border-radius: 14px; }')).toHaveLength(2);
    expect(nestedBoxIssues('.ebda-product-panel { box-shadow: 0 1px 2px #000; }')).toHaveLength(1);
  });
  it('allows one-sided rules, dots and unrelated cards; honours design-allow with a reason', () => {
    expect(nestedBoxIssues('.ebda-chat-in { border-inline-start: 1px solid #aaa; }')).toEqual([]);
    expect(nestedBoxIssues('.ebda-journey-dot { border-radius: 50%; background: #aaa; }')).toEqual([]);
    expect(nestedBoxIssues('.pricing-card { border: 1px solid #ddd; border-radius: 14px; }')).toEqual([]);
    expect(nestedBoxIssues('.ebda-ticket { /* design-allow: nested-box - printable receipt */\n border: 1px solid #aaa; }')).toEqual([]);
  });
});
describe('v2.2 hero ground guard', () => {
  it('flags a cream hero in markup and CSS, passes a night hero', () => {
    expect(heroGroundIssues('<section class="hero" data-ground="cream">')).toHaveLength(1);
    expect(heroGroundIssues('<section class="ebda-band hero ebda-band-cream">')).toHaveLength(1);
    expect(heroGroundIssues('.hero { background: var(--ebda-cream-app); }')).toHaveLength(1);
    expect(heroGroundIssues('.hero-wrap { background-color: #FAF8F3; }')).toHaveLength(1);
    expect(heroGroundIssues('<section class="ebda-band hero" data-ground="night">\n.hero { background: var(--ebda-night); }')).toEqual([]);
    expect(heroGroundIssues('<section class="reading" data-ground="cream">')).toEqual([]);
  });
});
