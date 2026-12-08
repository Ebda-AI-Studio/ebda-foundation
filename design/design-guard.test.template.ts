// TEMPLATE for a product's design guard test (copy into the product; not run here). Fails on banned backgrounds, Arabic letter-spacing, ornament assets,
// logo drift, dead links, targets under 44 px (48 px in merchant flows), a second font family and orange. Adjust the globs, LOGOS and MERCHANT_FLOW to the product.
// Instantiate: copy to tests/design-guard.test.ts and replace `<vendored-path>` with where `ebda-foundation sync` vendored design-guards.ts (it imports ./brand-assets and ./tokens, vendored beside it).
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { arabicSpacingIssues, cssIssues, demoRasterIssues, fontFamilyIssues, infoIssues, linkIssues, logoParityIssues, orangeIssues, ornamentIssues, surfaceSourceIssues, targetSizeIssues, tokenCopyIssues } from '<vendored-path>/design-guards';

const walk = (d: string): string[] => (existsSync(d) ? readdirSync(d).flatMap((n) => (n === 'node_modules' ? [] : statSync(join(d, n)).isDirectory() ? walk(join(d, n)) : [join(d, n)])) : []);
const SRC = walk('src').filter((f) => /\.(css|tsx?|html)$/.test(f));
const text = Object.fromEntries(SRC.map((f) => [f, readFileSync(f, 'utf8')]));
// Files under a merchant-flow directory (the one-handed merchant screens) get the 48 px floor instead of 44 px; mark single elements with the `merchant-flow` class.
const MERCHANT_FLOW = /(?:^|\/)merchant-flow\//;
const LOGOS = { 'public/logo.svg': '03d-symbol-gold.svg', 'public/icon.svg': '05d-favicon-32.svg' }; // product file -> assets/brand file

it('no banned backgrounds', () => expect(Object.entries(text).flatMap(([f, s]) => cssIssues(s).map((i) => `${f}:${i.line} ${i.rule}`))).toEqual([]));
it('no letter-spacing on Arabic', () => expect(Object.entries(text).flatMap(([f, s]) => arabicSpacingIssues(s).map((i) => `${f}:${i.line}`))).toEqual([]));
it('no ornament assets or references', () => expect(ornamentIssues({ ...text, ...Object.fromEntries(walk('public').map((f) => [f, ''])) })).toEqual([]));
it('logo and favicon equal assets/brand', () => expect(logoParityIssues(LOGOS, (p) => (existsSync(p) ? readFileSync(p) : undefined))).toEqual([]));
it('public links are real', () => expect(Object.entries(text).flatMap(([f, s]) => linkIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('marketing/company pages use no demo-store rasters', () => expect(Object.entries(text).flatMap(([f, s]) => demoRasterIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('interactive targets are at least 44 px (48 px on merchant flows)', () => expect(Object.entries(text).flatMap(([f, s]) => targetSizeIssues(s, { merchantFlow: MERCHANT_FLOW.test(f) }).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('one font family: the Plex pair', () => expect(Object.entries(text).flatMap(([f, s]) => fontFamilyIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('no orange hue', () => expect(Object.entries(text).flatMap(([f, s]) => orangeIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('foundation colours come from their variables', () => expect(Object.entries(text).flatMap(([f, s]) => tokenCopyIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('the surface loads tokens.css and the Plex files', () => expect(surfaceSourceIssues(text).map((i) => i.text)).toEqual([]));
it('info is steel, not blue', () => expect(Object.entries(text).flatMap(([f, s]) => infoIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
// Cookie bar geometry: in a Playwright test at 390 and 1440, expect(cookieBarIssues(await page.locator('.ebda-cookie-bar').boundingBox(), page.viewportSize())).toEqual([]).
