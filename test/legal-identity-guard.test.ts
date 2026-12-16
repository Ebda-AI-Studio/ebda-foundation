import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { EBDA } from '../packages/foundation/src/brand';
import { FACTS } from '../packages/foundation/src/facts';

// LEGAL-MATCH-CONTRACT-1: the company's legal identity is spelled exactly as in its founding contract, and the brand is never presented as the legal name.
// The strings are written as code points on purpose, so an editor or a "fix the hamza" pass cannot silently change them.
const LEGAL_NAME_AR = 'ابدأ ستوديو لتكنولوجيا المعلومات';
const LEGAL_FORM_AR = 'شركة شخص واحد محدودة المسئولية';
// LEGALNAME-ARABIC-1 (DECISIONS.md, 2026-12-14): the legal name is the Arabic one ONLY until the papers give an official English form; the
// English surfaces print the Arabic name, and "Ebda AI Studio" is the trading name (never a legal name).
const LEGAL_NAME_EN = LEGAL_NAME_AR;
const LEGAL_FORM_EN = 'One-Person Limited Liability Company';

const ROOT = resolve(__dirname, '..');
const walk = (d: string): string[] => readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)]));

describe('legal identity (EBDA and FACTS carry the contract wording)', () => {
  for (const [label, c] of [['EBDA', EBDA.company], ['FACTS', FACTS.company]] as const) {
    it(`${label}: name, form and full name, letter by letter`, () => {
      expect(c.legalNameAr).toBe(LEGAL_NAME_AR);
      expect(c.legalNameEn).toBe(LEGAL_NAME_EN);
      expect(c.legalFormAr).toBe(LEGAL_FORM_AR);
      expect(c.legalFormEn).toBe(LEGAL_FORM_EN);
      expect(c.legalFullNameAr).toBe(`${LEGAL_NAME_AR} ${LEGAL_FORM_AR}`);
      expect(c.legalFullNameEn).toBe(`${LEGAL_NAME_EN}, ${LEGAL_FORM_EN}`);
    });
    it(`${label}: the form keeps the contract's hamza-on-ya spelling, never «المسؤولية»`, () => {
      expect(c.legalFormAr.endsWith('المسئولية')).toBe(true);
      expect(c.legalFormAr).not.toContain('المسؤولية');
      expect(c.legalFullNameAr).not.toContain('استوديو');
    });
    it(`${label}: the legal founding is the contract date, not the product start`, () => {
      expect(c.foundedOn).toBe('2026-12-01');
    });
    it(`${label}: the seat is Cairo and NO registration number is stated (the commercial register and the tax card are not issued yet, COMPANY-LEGAL-1215)`, () => {
      expect(c.seatCityEn).toBe('Cairo');
      expect(c.seatCityAr).toBe('القاهرة');
      expect(Object.keys(c).filter((k) => /regist|tax|vat|cr[A-Z_]|commercial|licen[cs]e/i.test(k))).toEqual([]);
    });
    it(`${label}: the brand stays the brand (no legal form on it, no registered-mark sign)`, () => {
      expect(c.shortNameEn).toBe('Ebda AI Studio');
      expect(c.shortNameAr).toBe('ابدأ ستوديو للذكاء الاصطناعي');
      expect(JSON.stringify(c)).not.toMatch(/[®™]/);
    });
  }
});

describe('no retired legal name or spelling ships anywhere in the foundation sources', () => {
  const FORBIDDEN: [RegExp, string][] = [
    [/ابدأ استوديو/, 'the Arabic brand is spelled «ستوديو», without the alef (AR-STUDIO-NAME-1)'],
    [/للذكاء الاصطناعي والبرمجيات والتسويق الرقمي/, 'the retired legal name'],
    [/Ebda Studio for Artificial Intelligence/, 'the retired English legal name'],
    [/\bEbda Studio\b/, 'there is no English legal name until the papers give one: the legal name is the Arabic one only (LEGALNAME-ARABIC-1)'],
    [/شركة شخص واحد محدودة المسؤولية|شركة الشخص الواحد/, 'the legal form is spelled as the contract spells it'],
    [/Ebda AI Studio (?:LLC|Ltd|Limited|Inc)\b/, 'the brand is not a legal entity'],
  ];
  const files = [
    ...walk(join(ROOT, 'packages/foundation/src')),
    ...walk(join(ROOT, 'legal')),
  ].filter((f) => /\.(ts|md)$/.test(f) && !f.endsWith('legal-identity-guard.test.ts'));
  it('scans the shipped sources', () => expect(files.length).toBeGreaterThan(20));
  for (const [re, why] of FORBIDDEN)
    it(`forbids ${re} (${why})`, () => {
      const hits = files.filter((f) => re.test(readFileSync(f, 'utf8'))).map((f) => f.slice(ROOT.length + 1));
      expect(hits).toEqual([]);
    });
});

describe('no commercial register or tax number is printed in the shipped legal text', () => {
  // the papers are NOT issued yet (COMPANY-LEGAL-1215): a register or tax number in a legal text would be an invented one
  const NUMBERED = /(?:commercial (?:register|registration)|tax (?:card|id|number|registration)|السجل التجاري|البطاقة الضريبية|رقم ضريبي|الرقم الضريبي)[^\n]{0,60}\d{4,}/i;
  const files = [...walk(join(ROOT, 'legal')), ...walk(join(ROOT, 'packages/foundation/src'))].filter(
    (f) => /\.(ts|md)$/.test(f) && !f.endsWith('legal-identity-guard.test.ts')
  );
  it('has none', () => {
    const hits = files.filter((f) => NUMBERED.test(readFileSync(f, 'utf8'))).map((f) => f.slice(ROOT.length + 1));
    expect(hits).toEqual([]);
  });
});

describe('the Chat legal documents name the legal entity as the contracting party', () => {
  const docs = ['terms', 'privacy', 'dpa'].flatMap((d) => [`ar/whatsapp-${d}.md`, `en/whatsapp-${d}.md`]);
  for (const f of docs)
    it(`${f} identifies the company with its legal name and form, and the brand only as "known as"`, () => {
      const text = readFileSync(join(ROOT, 'legal/whatsapp', f), 'utf8');
      const ar = f.startsWith('ar/');
      expect(text).toContain(ar ? `${EBDA.company.legalFullNameAr}، المعروفة باسم ${EBDA.nameAr}` : `${EBDA.company.legalFullNameEn}, trading as ${EBDA.name}`);
      expect(text).toContain(ar ? `ومقرها ${EBDA.company.seatCityAr}، مصر` : `based in ${EBDA.company.seatCityEn}, Egypt`);
    });
});
