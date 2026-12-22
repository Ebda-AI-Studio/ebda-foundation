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
  'whatsapp/ar/whatsapp-privacy.md': 'f87283e80c38943857e07cbadfd436aba4cb497ee3320fd101e46bb41a6b0e7f',
  'whatsapp/ar/whatsapp-terms.md': '30aefb960d314485865c2de272ea446e4ffdf0d69aaac1fe2636552c205befd5',
  'whatsapp/en/whatsapp-dpa.md': 'e07e37c5c320cd850e77a03e9bc33869daee3dbedec93b057df8620ef201a1d2',
  'whatsapp/en/whatsapp-privacy.md': '2912338a634a5f1afe09cd3a6b3cdd492554e1b325ea3ff63b8733352b955fbf',
  'whatsapp/en/whatsapp-terms.md': '32ab2c0392eb7277c869823fcda253f6d924305c42c10f24c22c2e8af7fb4059',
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
