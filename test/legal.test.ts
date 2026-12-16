import { createHash } from 'node:crypto';
import { readdirSync, readFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { expect, it } from 'vitest';

// Counsel-approved legal text (Ahmad 2026-11-19, Ruling LEGAL-FINAL-1 follow-up; Store #966) lives here byte for byte and every product vendors it, so
// the consumer lock (sha256 per file) is the pin that replaced Chat's hand-kept LEGAL_PINS. Changing a file means a new pin HERE (the reminder), a new
// foundation tag, and a re-vendor in the Store and Chat; never a reworded clause. The Store publishes these on ebda.app.
const LEGAL = resolve(__dirname, '../legal');
const PINS: Record<string, string> = {
  'clauses/VAT-0-clause.md': '9e308d934800b655673aa0491ec88f822811e79bc01793d7ca43067fd22c50a0',
  'whatsapp/ar/whatsapp-dpa.md': '2b25207d8079944f8eb671e656ca0b04c23089f7ad689d2a3adac3dae073b12f',
  'whatsapp/ar/whatsapp-privacy.md': '9b618de874c84e8f66a29bda05e08e8bf78fef9ca2993cd61e52e2738fd110d4',
  'whatsapp/ar/whatsapp-terms.md': '824ddd5901e11ec823eba6ffd78684b52442fca4dfdb0b39269b927e3b98151d',
  'whatsapp/en/whatsapp-dpa.md': 'ea3a3768a4b437984621ef5fba9b5a4843ed7888806d017569eed0884d45324a',
  'whatsapp/en/whatsapp-privacy.md': '486b9a0bd374d507d1abcf42a1b5ceebe35188451e2f57bc7d9ccd4ca7fd3d5a',
  'whatsapp/en/whatsapp-terms.md': '2021816a61296aac02436a5e38ff374667aff6b6462602d70b6dc815c888c4fb',
};
const walk = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]));

it('legal/ holds exactly the pinned files, byte for byte', () => {
  const files = walk(LEGAL).map((f) => f.slice(LEGAL.length + 1)).sort();
  expect(files).toEqual(Object.keys(PINS).sort());
  for (const f of files) expect(createHash('sha256').update(readFileSync(join(LEGAL, f))).digest('hex'), f).toBe(PINS[f]);
});

it('the VAT-0 clause keeps its two paragraphs (English, Arabic) in the shape every consumer extracts', () => {
  const md = readFileSync(join(LEGAL, 'clauses/VAT-0-clause.md'), 'utf8');
  expect(/## English\n\n(.+)\n/.exec(md)?.[1]).toContain('We are not registered for value-added tax');
  expect(/## العربية\n\n(.+)\n/.exec(md)?.[1]).toContain('غير مسجّلين في ضريبة القيمة المضافة');
});
