// TEMPLATE for a product's design guard test (copy into the product; not run here). Fails on banned backgrounds, Arabic letter-spacing, ornament assets,
// logo drift and dead links. Adjust the globs and LOGOS to the product.
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { expect, it } from 'vitest';
import { arabicSpacingIssues, cssIssues, demoRasterIssues, heroGroundIssues, linkIssues, logoParityIssues, nestedBoxIssues, ornamentIssues } from '<vendored-path>/design-guards';

const walk = (d: string): string[] => (existsSync(d) ? readdirSync(d).flatMap((n) => (n === 'node_modules' ? [] : statSync(join(d, n)).isDirectory() ? walk(join(d, n)) : [join(d, n)])) : []);
const SRC = walk('src').filter((f) => /\.(css|tsx?|html)$/.test(f));
const text = Object.fromEntries(SRC.map((f) => [f, readFileSync(f, 'utf8')]));
const LOGOS = { 'public/logo.svg': '03d-symbol-gold.svg', 'public/icon.svg': '05d-favicon-32.svg' }; // product file -> assets/brand file

it('no banned backgrounds', () => expect(Object.entries(text).flatMap(([f, s]) => cssIssues(s).map((i) => `${f}:${i.line} ${i.rule}`))).toEqual([]));
it('no letter-spacing on Arabic', () => expect(Object.entries(text).flatMap(([f, s]) => arabicSpacingIssues(s).map((i) => `${f}:${i.line}`))).toEqual([]));
it('no ornament assets or references', () => expect(ornamentIssues({ ...text, ...Object.fromEntries(walk('public').map((f) => [f, ''])) })).toEqual([]));
it('logo and favicon equal assets/brand', () => expect(logoParityIssues(LOGOS, (p) => (existsSync(p) ? readFileSync(p) : undefined))).toEqual([]));
it('public links are real', () => expect(Object.entries(text).flatMap(([f, s]) => linkIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('marketing/company pages use no demo-store rasters', () => expect(Object.entries(text).flatMap(([f, s]) => demoRasterIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('no card inside the journey or a product panel (v2.2)', () => expect(Object.entries(text).flatMap(([f, s]) => nestedBoxIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
it('no hero on a cream ground (v2.2)', () => expect(Object.entries(text).flatMap(([f, s]) => heroGroundIssues(s).map((i) => `${f}:${i.line} ${i.text}`))).toEqual([]));
// Cookie bar geometry: in a Playwright test at 390 and 1440, expect(cookieBarIssues(await page.locator('.ebda-cookie-bar').boundingBox(), page.viewportSize())).toEqual([]).
