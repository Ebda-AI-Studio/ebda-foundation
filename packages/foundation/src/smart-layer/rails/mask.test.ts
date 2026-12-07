import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { maskForModel, maskPhones } from './mask';

const v = JSON.parse(readFileSync(new URL('../../../../../vectors/smart-layer-mask.json', import.meta.url), 'utf8')) as { cases: Array<{ in: string; out: string }> };

describe('maskForModel', () => {
  for (const c of v.cases) it(`vector: ${JSON.stringify(c.in)}`, () => expect(maskForModel(c.in)).toBe(c.out));
  it('leaves order numbers, prices and quantities alone', () => {
    const s = 'طلب 1001 بسعر 250.50 جنيه، عايز 3 قطع';
    expect(maskForModel(s)).toBe(s);
  });
  it('a phone split by bidi marks and zero-width joiners is still masked', () => {
    expect(maskForModel('0100‎123‏4567')).toBe('[phone]');
  });
  it('returns an empty string for empty input', () => expect(maskForModel('')).toBe(''));

  describe('record ids (UUIDs)', () => {
    it('the reported id from the review comes through whole', () => {
      const id = '644d9364-a8b2-4785-9660-4a66f5a62200';
      expect(maskForModel(id)).toBe(id);
      expect(maskPhones(id)).toBe(id);
    });
    it('property: 20000 random UUIDs, alone, in a sentence, in JSON and in Arabic text, are never changed', () => {
      for (let i = 0; i < 20000; i++) {
        const id = randomUUID();
        for (const t of [id, id.toUpperCase(), `id: ${id}`, `{"id":"${id}","name":"x"}`, `المنتج (${id}) سعره 250`, `[${id}, ${randomUUID()}]`]) {
          expect(maskForModel(t)).toBe(t);
        }
      }
    });
    it('ids made mostly of digits (long digit runs) survive', () => {
      for (const id of ['12345678-1234-4234-8234-123456789012', '00000000-0000-4000-8000-000000000000', '20241207-0100-4123-9456-012345678901', '01943f1e-0000-7000-b000-123456789012']) expect(maskForModel(id)).toBe(id);
    });
    it('an all-digit string in UUID form without the version and variant marks is not an id: it is masked', () => {
      for (const t of ['12345678-1234-1234-1234-123456789012', '01001234-5678-9012-3456-789012345678', '12345678-1234-9234-8234-123456789012', '12345678-1234-4234-1234-123456789012', '12345678-1234-0234-8234-123456789012']) {
        const out = maskForModel(t);
        expect(out, t).toMatch(/\[(phone|card)\]/);
        expect(out, t).not.toMatch(/\d{8}/);
      }
    });
    it('a phone next to an id is masked and the id is not', () => {
      const id = '644d9364-a8b2-4785-9660-4a66f5a62200';
      expect(maskForModel(`01001234567 ${id}`)).toBe(`[phone] ${id}`);
      expect(maskForModel(`${id} 01001234567`)).toBe(`${id} [phone]`);
      expect(maskForModel(`${id}, +20 100 123 4567`)).toBe(`${id}, [phone]`);
      expect(maskForModel(`كلم 01001234567 عن ${id}.`)).toBe(`كلم [phone] عن ${id}.`);
      expect(maskForModel(`${id}\n٠١٠٠١٢٣٤٥٦٧`)).toBe(`${id}\n[phone]`);
    });
    it('a phone glued to an id is masked (the glued run is not an id)', () => {
      const id = '644d9364-a8b2-4785-9660-4a66f5a62200';
      for (const t of [`${id}01001234567`, `01001234567${id}`, `01001234567-${id}`, `${id}-01001234567`]) {
        const out = maskForModel(t);
        expect(out).toContain('[phone]');
        expect(out).not.toContain('01001234567');
      }
    });
    it('nothing else became visible: a phone dressed as part of an almost-UUID is still masked', () => {
      for (const t of [
        '01001234-5678-9012-3456-78901234', // last group too short
        '01001234567-1234-1234-1234-123456789012', // first group too long
        '12345678-1234-1234-1234-1234567890123', // last group too long
        '12345678-1234-1234-1234-123456789012-1234', // extra group
        '0100-1234-5678-9012', // four groups
        '1234567-1234-1234-1234-123456789012', // first group too short
        'x01001234567-4785-9660-4a66-f5a62200aaaa',
        '+20-100-1234-567-8901',
      ]) {
        const out = maskForModel(t);
        expect(out, t).toMatch(/\[(phone|card)\]/);
        expect(out, t).not.toMatch(/\d{8}/);
      }
    });
    it('an id followed by a dot and a letter or digit is a host name part, not an id', () => {
      const out = maskForModel('20241207-0100-4123-9456-012345678901.example.com');
      expect(out).not.toMatch(/\d{8}/);
      expect(maskForModel('20241207-0100-4123-9456-012345678901.')).toBe('20241207-0100-4123-9456-012345678901.');
    });
    it('an e-mail with an id as its local part is still masked', () => {
      const id = '644d9364-a8b2-4785-9660-4a66f5a62200';
      expect(maskForModel(`${id}@example.com`)).toBe('[email]');
    });
    it('a private-use character typed by the sender cannot swap in an id', () => {
      const id = '644d9364-a8b2-4785-9660-4a66f5a62200';
      expect(maskForModel(`\uE000 ${id}`)).toBe(`\uFFFD ${id}`);
    });
  });
});
