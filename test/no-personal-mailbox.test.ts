import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// This repo is public: no tracked file may hold a real personal mailbox address (a free-mail provider domain).
// Made-up fixture names below, example domains (.test, .invalid, example.*) and company domains pass.
const FREE_MAIL = /[A-Za-z0-9._+-]+@(?:gmail|googlemail|outlook|hotmail|live|icloud|me|yahoo|proton|protonmail|aol)\.[A-Za-z.]+/gi;
const MADE_UP_LOCALS = new Set(['jane', 'jane.doe', 'jane+tag', 'john', 'john.doe', 'bob', 'ahmad', 'user', 'name', 'someone', 'test']);

export function personalMailboxes(text: string): string[] {
  return (text.match(FREE_MAIL) ?? []).filter((a) => !MADE_UP_LOCALS.has(a.slice(0, a.indexOf('@')).toLowerCase().split('+')[0] ?? ''));
}

const ROOT = resolve(__dirname, '..');

describe('no personal mailbox address in a tracked file', () => {
  // built from pieces so this file holds no address of its own
  const real = (local: string, provider: string) => `${local}@${provider}.com`;
  it('flags a free-mail address with a real-looking name', () => {
    expect(personalMailboxes(`owner ${real('some.person', 'gmail')} here`)).toEqual([real('some.person', 'gmail')]);
    expect(personalMailboxes(real('x1', 'outlook'))).toHaveLength(1);
    expect(personalMailboxes(real('x1', 'icloud'))).toHaveLength(1);
    expect(personalMailboxes(real('x1', 'yahoo'))).toHaveLength(1);
    expect(personalMailboxes(real('x1', 'hotmail'))).toHaveLength(1);
  });
  it('passes made-up fixtures, example domains and company addresses', () => {
    expect(personalMailboxes(real('jane.doe', 'gmail'))).toEqual([]);
    expect(personalMailboxes('someone@example.com, a@b.test, c@d.invalid, support@ebdaaistudio.com')).toEqual([]);
  });
  it('no tracked file of this repo holds one', () => {
    const files = execFileSync('git', ['ls-files', '-z'], { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).split('\0').filter(Boolean);
    const hits: string[] = [];
    for (const f of files) {
      if (/\.(png|jpe?g|gif|webp|woff2?|ico|pdf|zip|mp4)$/i.test(f) || f.endsWith('package-lock.json')) continue;
      let text: string;
      try { text = readFileSync(resolve(ROOT, f), 'utf8'); } catch { continue; }
      if (personalMailboxes(text).length) hits.push(f);
    }
    expect(hits, 'files holding a personal mailbox address (names only)').toEqual([]);
  });
});
