import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { RESERVED_SLUGS, isDemoShowroomSlug, isReservedSlug, slugFormatError, slugify, slugifyWithFallback, suggestStoreSlugs, transliterateArabic } from './slugs';

const v = JSON.parse(readFileSync(new URL('../../../vectors/slugs.json', import.meta.url), 'utf8'));

describe('slugs', () => {
  it('format vectors', () => {
    for (const c of v.format) expect(slugFormatError(c.in), c.in).toBe(c.error);
  });
  it('reserved + demo vectors', () => {
    for (const s of v.reserved.yes) expect(isReservedSlug(s), s).toBe(true);
    for (const s of v.reserved.no) expect(isReservedSlug(s), s).toBe(false);
    for (const s of v.demoShowroom.yes) expect(isDemoShowroomSlug(s), s).toBe(true);
    for (const s of v.demoShowroom.no) expect(isDemoShowroomSlug(s), s).toBe(false);
    expect(isReservedSlug(null)).toBe(false);
  });
  it('the list is lowercase and unique', () => {
    expect(new Set(RESERVED_SLUGS).size).toBe(RESERVED_SLUGS.length);
    for (const s of RESERVED_SLUGS) expect(s).toBe(s.toLowerCase());
  });
});

describe('slugify (one slugifier, standard docs/standard/slugs.md)', () => {
  it('vectors', () => {
    for (const c of v.slugify) expect(slugify(c.in, c.opts), c.in).toBe(c.out);
  });
  it('fallback never empty', () => {
    expect(slugifyWithFallback('مقال', 'post', { ascii: true })).toMatch(/^post-[a-z0-9]+$/);
  });
});

describe('transliterateArabic + suggestStoreSlugs (UIUX F7)', () => {
  it('transliteration vectors', () => {
    for (const c of v.transliterate) expect(transliterateArabic(c.in), c.in).toBe(c.out);
  });
  it('suggestion vectors; every suggestion is a well-formed slug', () => {
    for (const c of v.suggest) {
      const got = suggestStoreSlugs(c.in);
      expect(got, c.in).toEqual(c.out);
      for (const s of got) expect(slugFormatError(s), s).toBeNull();
    }
  });
});

describe('slugify is linear (CodeQL js/polynomial-redos)', () => {
  it('100k hyphens, spaces and mixed separators finish under 100 ms; 1M chars under 1 s (a quadratic scan takes minutes there)', () => {
    for (const bad of ['-'.repeat(100_000), ' '.repeat(100_000), 'a' + '- '.repeat(50_000) + '!', '-'.repeat(100_000) + 'a']) {
      const t = performance.now();
      slugify(bad, { ascii: true });
      slugify(bad, { keepTrailingHyphen: true, max: 40 });
      expect(performance.now() - t).toBeLessThan(100);
    }
    const t1M = performance.now();
    expect(slugify('a- '.repeat(333_333) + '!', { ascii: true }).length).toBe(333_333 * 2 - 1);
    expect(performance.now() - t1M).toBeLessThan(1000);
    expect(slugify('-'.repeat(100_000) + 'a ' + '- '.repeat(1000))).toBe('a');
  });
});
