import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { findHardcodedHosts } from '../ops/zone-probe.mjs';

// Canon M09 (trust before ownership): a host is read from facts.ts / brand.ts, never typed again. These files still type one (comments included).
// The numbers only go down: a new hit fails, and so does a removed one until its number here is lowered.
const BASELINE: Record<string, number> = {
  'slugs.ts': 4,
  'smart-layer/eval/fake-adapter.ts': 1,
  'smart-layer/rails/links.ts': 5,
  'studio-pages.ts': 6,
  'tech.css': 2,
  'tech.ts': 1,
};

const SRC = 'packages/foundation/src';
const walk = (dir: string): string[] =>
  readdirSync(dir, { withFileTypes: true }).flatMap((e) =>
    e.isDirectory() ? walk(`${dir}/${e.name}`) : /\.(ts|tsx|css|mjs|js)$/.test(e.name) ? [`${dir}/${e.name}`] : [],
  );

describe('hard-coded hosts in the foundation package (M09 ratchet)', () => {
  it('has no new one', () => {
    const files = walk(SRC).map((p) => ({ path: p.slice(SRC.length + 1), text: readFileSync(p, 'utf8') }));
    const hits: string[] = findHardcodedHosts(files, ['ebda.app', 'ebda.store', 'ebdaaistudio.com'], ['facts.ts', 'brand.ts']);
    const count: Record<string, number> = {};
    for (const h of hits) {
      const file = h.slice(0, h.indexOf(':'));
      count[file] = (count[file] ?? 0) + 1;
    }
    expect(count, hits.join('\n')).toEqual(BASELINE);
  });
});
