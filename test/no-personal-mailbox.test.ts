import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// This repo is public. What this guard covers: an address written out in a tracked text file, with `@` or its url-encoded form, at one of
// the free-mail providers listed here. It does NOT see other providers, a person's address at a company domain, binary files, an
// address put together from pieces (as below), or git history. Only the exact made-up fixture addresses in MADE_UP pass, never a bare name.
const ONE_DOMAIN = [
  'gmail.com', 'googlemail.com', 'icloud.com', 'me.com', 'mac.com', 'ymail.com', 'rocketmail.com', 'aol.com', 'proton.me', 'protonmail.com',
  'protonmail.ch', 'pm.me', 'mail.com', 'mail.ru', 'fastmail.com', 'fastmail.fm', 'tutanota.com', 'tutanota.de', 'tuta.io', 'tuta.com',
  'hey.com', 'hushmail.com', 'inbox.com', 'web.de', 'qq.com', '163.com', '126.com', 'zoho.com', 'zohomail.com',
];
const MANY_COUNTRIES = ['yahoo', 'hotmail', 'outlook', 'live', 'msn', 'gmx', 'yandex'];
const regexText = (s: string) => s.replaceAll(/[.*+?^${}()|[\]\\]/g, '\\$&'); // every special character, every occurrence
const FREE_MAIL = new RegExp(
  `[a-z0-9._+-]+(?:@|%(?:25)*40)(?:${ONE_DOMAIN.map(regexText).join('|')}|(?:${MANY_COUNTRIES.join('|')})\\.[a-z]{2,3}(?:\\.[a-z]{2})?)(?![a-z0-9-])`,
  'gi',
);

// built from pieces so this file holds no address of its own
const at = (local: string, domain: string, sign = '@') => `${local}${sign}${domain}`;
const MADE_UP = new Set([
  ...['jane', 'jane.doe', 'jane+tag', 'jane.doe+legal'].map((l) => at(l, 'gmail.com')),
  ...['user', 'brien'].map((l) => at(l, 'mail.com')), // mask-emails.test.ts; url-scrub.test.ts (an apostrophe stands before the second)
]);

export function personalMailboxes(text: string): string[] {
  return (text.match(FREE_MAIL) ?? []).filter((a) => !MADE_UP.has(a.toLowerCase().replaceAll(/%(?:25)*40/g, '@')));
}

const ROOT = resolve(__dirname, '..');

describe('no free-mail address in a tracked text file, except the listed fixtures', () => {
  it.each([...ONE_DOMAIN, 'yahoo.com', 'yahoo.co.uk', 'hotmail.fr', 'outlook.com', 'live.com', 'msn.com', 'gmx.de', 'gmx.net', 'yandex.ru'])(
    'flags an address at %s',
    (domain) => {
      expect(personalMailboxes(`owner ${at('some.person', domain)}, here.`)).toEqual([at('some.person', domain)]);
    },
  );
  it('a first name alone is not a made-up address, with or without a +tag', () => {
    for (const local of ['ahmad', 'ahmad+tag', 'john', 'bob', 'test']) expect(personalMailboxes(at(local, 'gmail.com'))).toHaveLength(1);
  });
  it('a fixture is allowed at its own provider only', () => {
    expect(personalMailboxes(at('jane.doe', 'gmail.com'))).toEqual([]);
    expect(personalMailboxes(at('JANE.DOE', 'Gmail.COM'))).toEqual([]);
    expect(personalMailboxes(at('jane.doe', 'yahoo.com'))).toHaveLength(1);
  });
  it('finds the url-encoded form', () => {
    expect(personalMailboxes(`/u?email=${at('some.person', 'gmail.com', '%40')}&x=1`)).toHaveLength(1);
    expect(personalMailboxes(`/u?next=${at('some.person', 'gmail.com', '%2540')}`)).toHaveLength(1);
    expect(personalMailboxes(at('jane', 'gmail.com', '%40'))).toEqual([]);
  });
  it('passes example domains, company addresses and hosts that only start like a provider', () => {
    expect(personalMailboxes('someone@example.com, a@b.test, c@d.invalid, support@ebdaaistudio.com')).toEqual([]);
    const hosts = ['me.ebda.app', 'live.ebda.app', 'mail.ebda.app', 'gmail.community'];
    expect(personalMailboxes(hosts.map((h) => at('a', h)).join(' '))).toEqual([]);
  });
  it('no tracked file of this repo holds one', () => {
    const files = execFileSync('git', ['ls-files', '-z'], { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).split('\0').filter(Boolean);
    const hits: string[] = [];
    for (const f of files) {
      if (/\.(png|jpe?g|gif|webp|woff2?|ico|pdf|zip|mp4)$/i.test(f)) continue;
      let text: string;
      try { text = readFileSync(resolve(ROOT, f), 'utf8'); } catch { continue; }
      if (personalMailboxes(text).length) hits.push(f);
    }
    expect(hits, 'files holding a free-mail address (names only)').toEqual([]);
  });
});
