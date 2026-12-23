import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// NAME-AR-FINAL-1223: the Arabic company name is «ابدأ ستوديو للذكاء الاصطناعي», always in full. Refused anywhere that ships: «ابدأ AI Studio», and «ابدأ ستوديو»
// (with or without the alef) on its own. The registered legal name («ابدأ ستوديو لتكنولوجيا المعلومات») and «للتسعير» are other names.
const ROOT = resolve(__dirname, '..');
const WRONG_NAME = /ابدأ\s+(?:AI\s+Studio|(?:ستوديو|استوديو)(?!\s+(?:للذكاء الاصطناعي|لتكنولوجيا المعلومات|للتسعير)))|ابدأ\s+استوديو\s+للذكاء/g;

/** file -> how many times a wrong name is allowed there. None. */
const ALLOWED: Record<string, number> = {};

const SHIPPED = ['packages/foundation/src', 'legal', 'design', 'os/cloud'];
const walk = (d: string): string[] =>
  readdirSync(d, { withFileTypes: true }).flatMap((e) =>
    e.name === 'node_modules' || e.name.startsWith('.') ? [] : e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]
  );
const count = (text: string) => text.match(WRONG_NAME)?.length ?? 0;

describe('the Arabic company name is written in full', () => {
  const files = SHIPPED.flatMap((d) => walk(join(ROOT, d))).filter((f) => /\.(ts|js|mjs|html|md|json|txt|css|svg)$/.test(f));

  it('scans the shipped sources', () => expect(files.length).toBeGreaterThan(40));

  it('appears nowhere that ships', () => {
    const found: Record<string, number> = {};
    for (const f of files) {
      const n = count(readFileSync(f, 'utf8'));
      if (n) found[f.slice(ROOT.length + 1)] = n;
    }
    expect(found).toEqual(ALLOWED);
  });

  it('the guard bites, and lets the full and the other names through', () => {
    expect(count('من ابدأ AI Studio')).toBe(1);
    expect(count('ارجع لابدأ ستوديو')).toBe(1);
    expect(count('ابدأ استوديو')).toBe(1);
    expect(count('ابدأ استوديو للذكاء الاصطناعي')).toBe(1);
    expect(count('من ابدأ ستوديو للذكاء الاصطناعي')).toBe(0);
    expect(count('ابدأ ستوديو لتكنولوجيا المعلومات')).toBe(0);
    expect(count('ابدأ ستوديو للتسعير')).toBe(0);
  });
});
