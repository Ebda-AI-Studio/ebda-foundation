import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { GLOSSARY_BANNED, GLOSSARY_SCOPES, glossaryIssues } from './glossary';

const md = readFileSync(new URL('../../../design/copy-glossary.md', import.meta.url), 'utf8');
const norm = (s: string) => s.replace(/[ً-ٰٟـ]/g, '');

describe('G8 copy glossary (UIUX F4)', () => {
  it('flags each banned variant inside a scope, with its key path', () => {
    for (const b of GLOSSARY_BANNED) {
      const sentence = b.exact ? b.phrase : `اكتب ${b.phrase} هنا`;
      expect(glossaryIssues('ar.json', { login: { a: { b: sentence } } }), b.phrase).toContain(`ar.json:login.a.b: "${b.phrase}"`);
    }
  });
  it('accepts the glossary terms and the correct sign-in wording', () => {
    const ok = { login: { title: 'تسجيل الدخول', cta: 'ادخل', pw: 'كلمة السر', mail: 'الإيميل', back: 'ارجع لتسجيل الدخول', link: 'ابعت اللينك', busy: 'بندخّلك…', err: 'اكتب الإيميل' }, signup: { diff: 'كلمتين السر مش زي بعض.' } };
    expect(glossaryIssues('ar.json', ok)).toEqual([]);
  });
  it('reads only the scoped namespaces; an empty scope list reads everything', () => {
    const m = { products: { share: 'انسخ الرابط', link: 'رابط' }, onboarding: { signup: { pw: 'كلمة المرور' }, sent: { l: 'رابط الاسترجاع' }, flow: { x: 'رابط' } } };
    expect(glossaryIssues('ar.json', m)).toEqual(['ar.json:onboarding.signup.pw: "كلمة المرور"', 'ar.json:onboarding.sent.l: "رابط الاسترجاع"', 'ar.json:onboarding.sent.l: "رابط"']);
    expect(glossaryIssues('ar.json', m, []).length).toBeGreaterThan(3);
    expect(GLOSSARY_SCOPES).toContain('onboarding.sent');
  });
  it('ignores diacritics and does not hit longer words', () => {
    expect(glossaryIssues('a', { login: { x: 'سَجّل الدخول' } })).toEqual(['a:login.x: "سجّل الدخول"']);
    expect(glossaryIssues('a', { login: { x: 'الرابطة', y: 'المدخول' } })).toEqual([]);
  });
  it('flags clitic-prefixed forms but not longer words', () => {
    expect(glossaryIssues('a', { login: { x: 'انسخ الرابط' } })).toEqual(['a:login.x: "رابط"']);
    expect(glossaryIssues('a', { login: { x: 'اكتب بكلمة المرور' } })).toEqual(['a:login.x: "كلمة المرور"']);
    expect(glossaryIssues('a', { login: { x: 'ولرابط' } })).toEqual(['a:login.x: "رابط"']);
    expect(glossaryIssues('a', { login: { x: 'الرابطة والرابطات' } })).toEqual([]);
  });
  it('the Never column in design/copy-glossary.md and the code list are the same set (two-way, no drift)', () => {
    const rows = md.split('## Page titles')[0]!.split('\n').filter((l) => l.startsWith('| ') && l.split('|').length === 6).slice(1);
    const never = new Set(rows.flatMap((l) => (l.split('|')[4] ?? '').split('\u060C').map((x) => norm(x.trim().replace(/\u2026$/, '')))).filter(Boolean));
    const code = new Set(GLOSSARY_BANNED.map((b) => norm(b.phrase)));
    expect(never.size).toBeGreaterThan(15);
    for (const n of never) expect(code.has(n), `md only: ${n}`).toBe(true);
    for (const c of code) expect(never.has(c), `code only: ${c}`).toBe(true);
  });
});

describe('glossary matching is linear (CodeQL js/polynomial-redos)', () => {
  it('100k adversarial characters finish under 100 ms', () => {
    for (const bad of ['و'.repeat(100_000), 'ال'.repeat(50_000), ' '.repeat(100_000), 'رابط'.repeat(25_000)]) {
      const t = performance.now();
      glossaryIssues('a', { login: { x: bad } });
      expect(performance.now() - t).toBeLessThan(100);
    }
  });
});
