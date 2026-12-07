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
  'whatsapp/ar/whatsapp-dpa.md': 'cc50acca1e70f631b429dfa6dcaefcf9ef56ce92b167b64a1bfaf3a5feec3f73',
  'whatsapp/ar/whatsapp-privacy.md': 'f983eace306a8614a82a3f47a4a50a64822e3fa2b86133c02e504aed68189ce0',
  'whatsapp/ar/whatsapp-terms.md': '467a4f2dafc248629c174d65a498054799410d3d61d252558a18eb4d93185b44',
  'whatsapp/en/whatsapp-dpa.md': '2aa493ed78242bb9a3eb2320644ea9dce218138905f13faa9254de3299196096',
  'whatsapp/en/whatsapp-privacy.md': '20f4a1e8b988b2063d34047b1954c8d7f191dba45b22531e26d21b2e87520eb7',
  'whatsapp/en/whatsapp-terms.md': 'aa612d7b31d64991445f0a09aa11a7e5d82ad4582d5ac471ad8046e25eeaef03',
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
