// LAZY-LOAD-COST-STANDARD-1221: a time-zone Intl.DateTimeFormat built at import costs ~20 ms of a Worker's startup CPU (the ICU zone data
// loads on the first one). Foundation modules are imported by every product's Worker, so none builds an Intl formatter in its global scope.
import { readdirSync, readFileSync } from 'node:fs';
import { afterEach, describe, expect, it, vi } from 'vitest';

const RealDateTimeFormat = Intl.DateTimeFormat;
let built = 0;

afterEach(() => {
  Intl.DateTimeFormat = RealDateTimeFormat;
  vi.resetModules();
});

describe('instapay-extract builds its Cairo formatter on first use, not at import', () => {
  it('import constructs no Intl.DateTimeFormat; first use builds one; later uses reuse it', async () => {
    built = 0;
    class Counting extends RealDateTimeFormat {
      constructor(locales?: Intl.LocalesArgument, options?: Intl.DateTimeFormatOptions) {
        super(locales, options);
        built++;
      }
    }
    Intl.DateTimeFormat = Counting as unknown as typeof Intl.DateTimeFormat;
    const mod = await import('./instapay-extract');
    expect(built).toBe(0);
    // 2026-12-21 is winter time in Cairo (UTC+2): 10:00 Cairo is 08:00 UTC
    expect(mod.cairoWallTimeToEpoch('2026-12-21', '10:00')).toBe(Date.UTC(2026, 11, 21, 8, 0, 0));
    expect(built).toBe(1);
    mod.cairoWallTimeToEpoch('2026-07-01', '10:00');
    expect(built).toBe(1);
  });
});

describe('no foundation module builds an Intl formatter in its global scope', () => {
  it('no top-level `= new Intl.X(` in packages/foundation/src (non-test)', () => {
    const dir = new URL('./', import.meta.url);
    const offenders = readdirSync(dir)
      .filter(f => /\.(ts|tsx|mjs|js)$/.test(f) && !/\.test\./.test(f))
      .filter(f => /^(export )?(const|let|var) [^\n]*= *new Intl\./m.test(readFileSync(new URL(f, dir), 'utf8')));
    expect(offenders).toEqual([]);
  });
});
