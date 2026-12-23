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
  it('the retired Chat lockup is not shipped: the product is Ebda Chat (CHAT-FDN)', () => {
    expect(readdirSync(brandDir).filter((f) => /whatsapp/i.test(f))).toEqual([]);
    expect(Object.keys(BRAND_ASSET_SHA256).filter((f) => /04b-/.test(f))).toEqual(['04b-product-chat.svg']);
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

import { COLOUR_VARS, infoIssues, surfaceSourceIssues, tokenCopyIssues } from './design-guards';
import { fontFaceCss } from './tokens';
describe('a surface uses the foundation (SURFACE-TOKENS-1)', () => {
  it('COLOUR_VARS is every hex colour of tokens.css', () => {
    const css = readFileSync(new URL('./tokens.css', import.meta.url), 'utf8');
    expect(Object.fromEntries([...css.matchAll(/(--ebda-[a-z-]+):\s*(#[0-9A-Fa-f]{6});/g)].map((m) => [m[1], m[2]]))).toEqual(COLOUR_VARS);
  });
  it('token-copy: a copied value, the retired grey and a second declaration fail; variables, other colours, comments and a reasoned allow pass', () => {
    expect(tokenCopyIssues('a{color:#a9a49b}')[0]!.text).toContain('var(--ebda-night-muted)');
    expect(tokenCopyIssues('body{background:#FAFAFA}')).toHaveLength(1);
    expect(tokenCopyIssues(':root{--ebda-cream-ink: black}')).toHaveLength(1);
    expect(tokenCopyIssues('a{color:var(--ebda-gold);background:#fff;--ebda-cookie-bar-h:72px}\n/* gold is #B08D57 */')).toEqual([]);
    expect(tokenCopyIssues('/* design-allow: token-copy - e-mail clients have no variables */\na{color:#B08D57}')).toEqual([]);
  });
  it('a long hostile line stays fast', () => {
    const t0 = performance.now();
    tokenCopyIssues('--ebda-'.repeat(60_000));
    infoIssues(`--${'info-'.repeat(60_000)}`);
    expect(performance.now() - t0).toBeLessThan(1_000);
  });
  it('token-source and font-source: naming the family is not loading it', () => {
    const named = 'body{font-family:"IBM Plex Sans Arabic",sans-serif}';
    expect(surfaceSourceIssues({ 'a.css': named }).map((i) => i.rule)).toEqual(['token-source', 'font-source']);
    expect(surfaceSourceIssues({ 'a.css': `/* @import "foundation/tokens.css" */${named}` }).map((i) => i.rule)).toContain('token-source');
    expect(surfaceSourceIssues({ 'a.css': `@import "../foundation/tokens.css";\n${fontFaceCss('/fonts')}\n${named}` })).toEqual([]);
    expect(surfaceSourceIssues({ 'a.ts': "import '../foundation/tokens.css';\nconst css = fontFaceCss('/fonts');" })).toEqual([]);
  });
  it('info-blue: saturated blue fails in every spelling, steel and white pass', () => {
    for (const v of ['--info: 210 100% 50%', '--info-ink: 210 100% 72%', '--info: #0284c7', '--info-bg: #e0f2fe', '--info: hsl(210, 100%, 50%)']) expect(infoIssues(`:root{${v};}`), v).toHaveLength(1);
    for (const v of ['--info: 210 23% 38%', '--info: #4A6076', '--info-foreground: 0 0% 100%', '--info: var(--ebda-info)']) expect(infoIssues(`:root{${v};}`), v).toEqual([]);
  });
});

import { journeyHtml } from './cookie-bar';
describe('system journey', () => {
  it('v2.2 (DESIGN-V22-1): no box around a step, one dot per step on the gold line', () => {
    const css = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
    const rule = (sel: string) => css.split(`\n${sel} {`)[1]!.split('}')[0]!;
    expect(rule('.ebda-journey > li')).not.toMatch(/border|background|box-shadow/);
    expect(rule('.ebda-journey > li::before, .ebda-journey > li::after')).toMatch(/inline-size: 10px; block-size: 10px; border-radius: 50%/);
    expect(css).not.toMatch(/\.ebda-journey[^{]*\{[^}]*background: #fff/);
  });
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

import { cookieBarIssues, demoRasterIssues, storePhotoIssues } from './design-guards';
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

describe('product photos inside an HTML-built store', () => {
  const allowed = new Set(['/storefront/ring-1024.webp', '/storefront/window.webp']);
  const label = /AI-generated|مولّدة بالذكاء الاصطناعي/;
  const band = (img: string, text = 'Demo shop. The photos are AI-generated.') => `<section id="products"><p>${text}</p>${img}</section>`;
  it('passes allowed photos by exact name when the band is labelled, in both languages', () => {
    expect(storePhotoIssues(band('<img src="/storefront/ring-1024.webp" srcset="/storefront/window.webp 2x">'), allowed, label)).toEqual([]);
    expect(storePhotoIssues(band('<img src="/storefront/ring-1024.webp">', 'الصور مولّدة بالذكاء الاصطناعي.'), allowed, label)).toEqual([]);
  });
  it('fails a screenshot, a near-miss file name, and photos without the label', () => {
    expect(storePhotoIssues(band('<img src="/storefront/shots/home.webp">'), allowed, label)).toHaveLength(1);
    expect(storePhotoIssues(band('<img src="/storefront/ring-1024.webp?x=1">'), allowed, label)).toHaveLength(1);
    expect(storePhotoIssues(band('<img src="/storefront/ring-1024.webp">', 'A demo shop.'), allowed, label)).toHaveLength(1);
  });
  it('stays linear on a band with 100,000 "<" (no polynomial pattern)', () => {
    const t = Date.now();
    storePhotoIssues(`<section><img src="/storefront/window.webp">${'<'.repeat(100000)}`, allowed, label);
    storePhotoIssues(`<section>${'<img '.repeat(25000)}`, allowed, label);
    expect(Date.now() - t).toBeLessThan(2000);
  }, 30000);
  it('a band with no photos has nothing to label', () => {
    expect(storePhotoIssues(band('', 'Nothing here.'), allowed, label)).toEqual([]);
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

import { KNOWN_VARS, fontFamilyIssues, orangeIssues, targetSizeIssues } from './design-guards';

describe('target size (Decision 40, D12-016)', () => {
  it('flags CSS targets under 44 px, accepts 44 and var()', () => {
    expect(targetSizeIssues('.ebda-btn{min-block-size:40px}').map((i) => i.rule)).toEqual(['target-size']);
    expect(targetSizeIssues('button{height:32px}')).toHaveLength(1);
    expect(targetSizeIssues('a.cta{min-height:2.5rem}')).toHaveLength(1);
    expect(targetSizeIssues('.ebda-btn{min-block-size:44px;inline-size:100%}')).toEqual([]);
    expect(targetSizeIssues('button{min-height:var(--ebda-control-height)}')).toEqual([]);
    expect(targetSizeIssues('.card{height:20px}')).toEqual([]);
  });
  it('48 px on a merchant-flow (selector, tag marker, or file option)', () => {
    expect(targetSizeIssues('.merchant-flow button{min-height:44px}')).toHaveLength(1);
    expect(targetSizeIssues('.merchant-flow button{min-height:48px}')).toEqual([]);
    expect(targetSizeIssues('<button className="merchant-flow min-h-11">x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<button className="merchant-flow min-h-12">x</button>')).toEqual([]);
    expect(targetSizeIssues('.ebda-btn{min-height:44px}', { merchantFlow: true })).toHaveLength(1);
    expect(targetSizeIssues('.ebda-btn{min-height:44px}')).toEqual([]);
  });
  it('Tailwind classes: h-10 fails, h-11 and min-h-11 pass, min-h wins over small h, variants are stripped, non-interactive ignored', () => {
    expect(targetSizeIssues('<button className="h-10 px-3">x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<a href="/x" class="size-8">x</a>')).toHaveLength(1);
    expect(targetSizeIssues('<button className="h-[32px]">x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<button className="h-11">x</button>')).toEqual([]);
    expect(targetSizeIssues('<button className="h-8 min-h-11">x</button>')).toEqual([]);
    expect(targetSizeIssues('<button className="md:h-6">x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<div className="h-4 w-4">x</div>')).toEqual([]);
    expect(targetSizeIssues('<button className="px-3">x</button>')).toEqual([]);
  });
  it('the allow-list needs a reason', () => {
    expect(targetSizeIssues('/* design-allow: target-size - dense admin table */\nbutton{height:32px}')).toEqual([]);
    expect(targetSizeIssues('/* design-allow: target-size */\nbutton{height:32px}')).toHaveLength(1);
  });
  it('the foundation components.css itself passes', () => {
    expect(targetSizeIssues(readFileSync(new URL('./components.css', import.meta.url), 'utf8'))).toEqual([]);
  });
});

describe('one font family (D12-002)', () => {
  it('accepts the Plex pair, the token stack and var()', () => {
    expect(fontFamilyIssues('body{font-family:"IBM Plex Sans Arabic","IBM Plex Sans",system-ui,sans-serif}\n.a{font-family:var(--ebda-font-ui)}\n.b{font:500 1rem/1.5 var(--ebda-font-ui)}')).toEqual([]);
  });
  it('flags a second family, in font-family, font shorthand and Tailwind', () => {
    expect(fontFamilyIssues('body{font-family:Inter,sans-serif}').map((i) => i.rule)).toEqual(['font-family']);
    expect(fontFamilyIssues('.a{font-family:"Playfair Display",serif}')).toHaveLength(1);
    expect(fontFamilyIssues('.a{font:500 16px/1.5 Georgia,serif}')).toHaveLength(1);
    expect(fontFamilyIssues('<p className="font-serif">x</p>')).toHaveLength(1);
    expect(fontFamilyIssues('<p className="font-mono">x</p>')).toEqual([]);
    expect(fontFamilyIssues(`<p className="font-['Lora']">x</p>`)).toHaveLength(1);
    expect(fontFamilyIssues('<p className="font-semibold font-[600]">x</p>')).toEqual([]);
  });
  it('allow needs a reason; the foundation CSS passes', () => {
    expect(fontFamilyIssues('/* design-allow: font-family - merchant storefront look */\n.a{font-family:Lora}')).toEqual([]);
    expect(fontFamilyIssues(readFileSync(new URL('./components.css', import.meta.url), 'utf8'))).toEqual([]);
    expect(fontFamilyIssues(readFileSync(new URL('./tokens.css', import.meta.url), 'utf8'))).toEqual([]);
  });
});

describe('no orange hue (D12-002)', () => {
  it('flags #ff7a00 in hex, 3-digit hex, rgb and hsl forms', () => {
    expect(orangeIssues('.a{color:#ff7a00}').map((i) => i.rule)).toEqual(['orange']);
    expect(orangeIssues('.a{color:#F60}')).toHaveLength(1);
    expect(orangeIssues('.a{color:rgb(255,110,1)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:rgba(255 110 1 / .5)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:hsl(26 100% 50%)}')).toHaveLength(1);
  });
  it('gold, brass, night, white pass (METAL-1)', () => {
    expect(orangeIssues('.a{color:#B08D57;background:#0b0f1a;border:1px solid #fff;fill:rgb(176,141,87);stroke:hsl(38 35% 50%)}')).toEqual([]);
  });
  it('allow needs a reason; foundation CSS and tokens pass', () => {
    expect(orangeIssues('/* design-allow: orange - merchant preview swatch */\n.a{color:#ff7a00}')).toEqual([]);
    expect(orangeIssues('.a{color:#ff7a00} /* design-allow: orange */')).toHaveLength(1);
    expect(orangeIssues(readFileSync(new URL('./tokens.css', import.meta.url), 'utf8'))).toEqual([]);
    expect(orangeIssues(readFileSync(new URL('./components.css', import.meta.url), 'utf8'))).toEqual([]);
  });
});

describe('review round: var() resolution, inline styles, blind spots, ReDoS bounds', () => {
  it('var(--ebda-control-*) resolves to the token value, unknown var is an issue, declared vars resolve', () => {
    expect(targetSizeIssues('.ebda-btn{min-block-size:var(--ebda-control-height)}')).toEqual([]);
    expect(targetSizeIssues('.ebda-btn{min-height:var(--ebda-control-lg)}', { merchantFlow: true })).toEqual([]);
    expect(targetSizeIssues('button{min-height:var(--mystery)}')[0]?.text).toMatch(/unresolved var/);
    expect(targetSizeIssues(':root{--tap:32px}\nbutton{min-height:var(--tap)}')[0]?.text).toMatch(/32px < 44px/);
    expect(targetSizeIssues(':root{--tap:44px}\nbutton{min-height:var(--tap)}')).toEqual([]);
    expect(targetSizeIssues('button{min-height:var(--mystery, 44px)}')).toEqual([]);
    expect(targetSizeIssues('button{min-height:var(--mystery)}', { vars: { '--mystery': '48px' } })).toEqual([]);
  });
  it('the foundation control tokens are all at least 44 px (Decision 40)', () => {
    for (const [name, v] of Object.entries(KNOWN_VARS)) expect(v, name).toBeGreaterThanOrEqual(44);
    expect(KNOWN_VARS['--ebda-control-lg']).toBe(48);
  });
  it('every interactive size token (CONTROL, NAV) is at least 44 px', async () => {
    const { CONTROL, NAV } = await import('./tokens');
    for (const [k, v] of [...Object.entries(CONTROL).filter(([k]) => k !== 'radius'), ...Object.entries(NAV)]) expect(v, k).toBeGreaterThanOrEqual(44);
  });
  it('inline style attribute and JSX style object', () => {
    expect(targetSizeIssues('<button style="height:32px">x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<button style="min-height:44px">x</button>')).toEqual([]);
    expect(targetSizeIssues('<button style={{ height: 32 }}>x</button>')).toHaveLength(1);
    expect(targetSizeIssues("<button style={{ minHeight: '40px' }}>x</button>")).toHaveLength(1);
    expect(targetSizeIssues('<button style={{ minHeight: 44 }}>x</button>')).toEqual([]);
    expect(targetSizeIssues('<a href="/x" style={{ width: 20, height: 20 }}>x</a>')).toHaveLength(1);
  });
  it('className expressions and multi-line tags', () => {
    expect(targetSizeIssues('<button className={cn("h-8 px-2", open && "bg-x")}>x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<button\n  type="button"\n  className="h-8"\n>x</button>')).toHaveLength(1);
    expect(targetSizeIssues('<button onClick={() => a > b}>x</button>')).toEqual([]);
  });
  it('orange: keyword, oklch, Tailwind class; prose and comments are not flagged', () => {
    expect(orangeIssues('.a{color:orange}')).toHaveLength(1);
    expect(orangeIssues('.a{border:1px solid darkorange}')).toHaveLength(1);
    expect(orangeIssues('.a{color:oklch(0.72 0.19 50)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:oklch(70% 0.04 85)}')).toEqual([]);
    expect(orangeIssues('<p className="text-orange-500">x</p>')).toHaveLength(1);
    expect(orangeIssues('<p className="bg-gold">an orange is a fruit</p>')).toEqual([]);
    expect(orangeIssues('/* no orange here */\n.a{color:#B08D57}')).toEqual([]);
  });
  it('font-family spans lines; monospace generics pass; serif and unknown families do not', () => {
    expect(fontFamilyIssues('.a{\n  font-family:\n    "IBM Plex Sans Arabic",\n    Inter,\n    sans-serif;\n}')).toHaveLength(1);
    expect(fontFamilyIssues('code{font-family:ui-monospace,monospace}')).toEqual([]);
    expect(fontFamilyIssues('code{font-family:monospace}')).toEqual([]);
    expect(fontFamilyIssues('.a{font-family:serif}')).toHaveLength(1);
  });
  it('pathological input stays linear (time bound)', () => {
    const big = (n: number) => ({
      spaces: ' '.repeat(n), tags: '<a '.repeat(n), quotes: `<button className="${'h-1 '.repeat(n)}`, braces: `<button x={${'{'.repeat(n)}`, hex: '#'.repeat(n), fn: 'rgb('.repeat(n), font: `font-family:${' '.repeat(n)}x`, imp: `font-family:x${' '.repeat(n)}!`, vars: `--a:${'var(--a)'.repeat(n / 8)}`,
    });
    const run = (n: number) => {
      const t = Date.now();
      for (const v of Object.values(big(n))) { targetSizeIssues(v); fontFamilyIssues(v); orangeIssues(v); targetSizeIssues(`button{height:${v}}`); }
      return Date.now() - t;
    };
    run(2000); // warm up
    const t = run(20000);
    expect(t).toBeLessThan(3000);
  });
});

describe('review round 3: colour/font gaps and real linearity', () => {
  it('orange: alpha hex, hwb, lch, color(), uppercase keyword and function names', () => {
    expect(orangeIssues('.a{color:#ff7a0080}')).toHaveLength(1);
    expect(orangeIssues('.a{color:#f70a}')).toHaveLength(1);
    expect(orangeIssues('.a{color:hwb(28 0% 0%)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:lch(70% 100 60)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:color(srgb 1 0.48 0)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:ORANGE}')).toHaveLength(1);
    expect(orangeIssues('.a{color:RGB(255,122,0)}')).toHaveLength(1);
    expect(orangeIssues('.a{color:#B08D5780;background:hwb(38 30% 40%);fill:lch(60% 40 80);stroke:color(srgb 0.69 0.55 0.34)}')).toEqual([]);
  });
  it('font: JS fontFamily key (string and template values), quoted key, identifiers ignored', () => {
    expect(fontFamilyIssues("const s = { fontFamily: 'Inter, sans-serif' }")).toHaveLength(1);
    expect(fontFamilyIssues('const s = { fontFamily: "Playfair Display" }')).toHaveLength(1);
    expect(fontFamilyIssues('const s = { "fontFamily": `Lora, serif` }')).toHaveLength(1);
    expect(fontFamilyIssues("const s = { fontFamily: '\"IBM Plex Sans Arabic\", sans-serif' }")).toEqual([]);
    expect(fontFamilyIssues('const s = { fontFamily: FONT.stack }')).toEqual([]);
  });
  it('repeated and minified input is linear (time bound per input, all three guards)', () => {
    const cases: Record<string, string> = {
      'font-family x20000': 'font-family:'.repeat(20000), 'font-family x200000': 'font-family:'.repeat(200000),
      'minified font-family 340KB': 'a{font-family:x;}'.repeat(20000), 'minified orange 300KB': 'a{color:orange}'.repeat(20000),
      'minified hex': 'a{color:#ff7a00}'.repeat(20000), 'open braces': '{'.repeat(50000), 'buttons': 'button{height:1px}'.repeat(20000),
      'tags': '<button className="h-1">'.repeat(20000), 'lt-brace': '<a {'.repeat(20000), 'js keys': "fontFamily:'x',".repeat(20000), 'hash': '#abc '.repeat(60000),
    };
    for (const [name, v] of Object.entries(cases)) {
      const t = Date.now();
      targetSizeIssues(v); fontFamilyIssues(v); orangeIssues(v);
      expect(Date.now() - t, name).toBeLessThan(1500);
    }
  });
});

describe('tick boxes and radios', () => {
  it("components.css colours them gold, at zero specificity so a product's own colour wins", () => {
    const css = readFileSync(new URL('./components.css', import.meta.url), 'utf8');
    expect(css).toMatch(/:where\(input\[type='checkbox'\], input\[type='radio'\]\)\s*\{\s*accent-color: var\(--ebda-gold\);\s*\}/);
  });
});
