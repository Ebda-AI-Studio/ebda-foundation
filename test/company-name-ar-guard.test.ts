import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// NAME-AR-AI-STUDIO-1223: the Arabic company name shown on our sites is «ابدأ AI Studio». The old name (full or shortened, with or without the
// alef) may not come back anywhere that ships. The registered legal name («ابدأ ستوديو لتكنولوجيا المعلومات») is another name and stays.
const ROOT = resolve(__dirname, '..');
const OLD_NAME = /ابدأ\s+(?:ستوديو|استوديو)(?!\s+(?:لتكنولوجيا المعلومات|للتسعير))/g;

/** file -> how many times the old name is allowed there. None: the legal text changed too (LEGAL-NAME-AR-1223). */
const ALLOWED: Record<string, number> = {};

const SHIPPED = ['packages/foundation/src', 'legal', 'design', 'os/cloud'];
const walk = (d: string): string[] =>
  readdirSync(d, { withFileTypes: true }).flatMap((e) =>
    e.name === 'node_modules' || e.name.startsWith('.') ? [] : e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]
  );
const count = (text: string) => text.match(OLD_NAME)?.length ?? 0;

describe('the old Arabic company name stays gone', () => {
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

  it('the guard bites, and lets the other names through', () => {
    expect(count('من ابدأ ستوديو للذكاء الاصطناعي')).toBe(1);
    expect(count('ارجع لابدأ ستوديو')).toBe(1);
    expect(count('ابدأ استوديو')).toBe(1);
    expect(count('ابدأ ستوديو لتكنولوجيا المعلومات')).toBe(0);
    expect(count('ابدأ AI Studio')).toBe(0);
  });
});
