import { lstatSync, readFileSync } from 'node:fs';
import { expect, it } from 'vitest';

const read = (p: string) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');

it('ops/is-main.mjs is a regular file equal to os/ops/lib/is-main.mjs', () => {
  expect(lstatSync(new URL('../ops/is-main.mjs', import.meta.url)).isSymbolicLink()).toBe(false);
  expect(read('ops/is-main.mjs')).toBe(read('os/ops/lib/is-main.mjs'));
});
