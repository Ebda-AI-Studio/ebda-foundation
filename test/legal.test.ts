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
  'whatsapp/ar/whatsapp-dpa.md': 'ea0801ce66731a61a50d6cd6d50514e7ae5e9e8df8f549ad84b52e010b55e912',
  'whatsapp/ar/whatsapp-privacy.md': '8eb2cb95693b736b90d65df74b64254416c1d997b539cf6ebb8a310d65bcce87',
  'whatsapp/ar/whatsapp-terms.md': '682bb9dae6e6b8b174184856fa37d09b1e6856ea42e876f7e1f0bb39c6962404',
  'whatsapp/en/whatsapp-dpa.md': 'e07e37c5c320cd850e77a03e9bc33869daee3dbedec93b057df8620ef201a1d2',
  'whatsapp/en/whatsapp-privacy.md': 'fbc3a2c092f634ef13e6790d2e97bf1bde76d240169472021d5d3bf0ffc9571e',
  'whatsapp/en/whatsapp-terms.md': 'b1ab2d7d600f7d602bc1cc1312dd86fa208cfa83c76ee355bfff7f5cd24c5cda',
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
