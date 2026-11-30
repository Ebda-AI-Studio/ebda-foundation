import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { formatChange, formatRate } from './change';

const v = JSON.parse(readFileSync(new URL('../../../vectors/change.json', import.meta.url), 'utf8'));

describe('formatChange / formatRate (UIUX F6 small-base rule)', () => {
  it('change vectors (1->3 words, 100->150 +50%, 3->66 words)', () => {
    for (const c of v.change) expect(formatChange(c.prev, c.curr, c.locale), `${c.prev}->${c.curr}`).toBe(c.out);
  });
  it('rate vectors (denominator >= 30)', () => {
    for (const c of v.rate) expect(formatRate(c.num, c.den, c.locale), `${c.num}/${c.den}`).toBe(c.out);
  });
  it('non-finite input never prints NaN%', () => {
    expect(formatChange(Number.NaN, 3, 'en')).not.toContain('NaN%');
  });
});
