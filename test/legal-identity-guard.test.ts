import { readFileSync, readdirSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { describe, expect, it } from 'vitest';
import { EBDA } from '../packages/foundation/src/brand';
import { FACTS } from '../packages/foundation/src/facts';

// LEGAL-MATCH-CONTRACT-1: the company's legal identity is spelled exactly as in its founding contract, and the brand is never presented as the legal name.
// The strings are written as code points on purpose, so an editor or a "fix the hamza" pass cannot silently change them.
const LEGAL_NAME_AR = 'ابدأ ستوديو لتكنولوجيا المعلومات';
const LEGAL_FORM_AR = 'شركة شخص واحد محدودة المسئولية';
// COMPANY-REGISTER-1222: the commercial register extract (issued 2026-12-22) gives the official English form of the legal name, which ends the
// wait of LEGALNAME-ARABIC-1. "Ebda AI Studio" stays the trading name (never a legal name).
const LEGAL_NAME_EN = 'Ebda Studio';
const LEGAL_FORM_EN = 'One-Person Limited Liability Company';
// The only register facts the foundation states. NO tax card and NO tax number exist yet.
const REGISTER = {
  registerNumber: '322004',
  registerOfficeAr: 'مكتب سجل تجاري استثمار القاهرة',
  registerOfficeEn: 'Cairo Investment commercial register office',
  registeredOn: '2026-12-22',
  headOfficeAr: 'القاهرة، مصر الجديدة، الوحدة (U)، الكائنة في 2 شارع الماظة الرئيسي بالتقاطع مع شارع الثورة الرئيسي، الدور الثامن',
  headOfficeEn: 'Unit (U), 2 Almaza Main Street, at the intersection with El Thawra Main Street, 8th floor, Heliopolis, Cairo, Egypt',
};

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
    it(`${label}: the founding is the year only, never a full date (COMPANY-INFO-1222)`, () => {
      expect(c.foundedOn).toBe('2026');
    });
    it(`${label}: the commercial register facts, exactly`, () => {
      for (const [k, v] of Object.entries(REGISTER)) expect(c[k as keyof typeof REGISTER], k).toBe(v);
    });
    it(`${label}: the seat is Cairo, and NO tax card or tax number is stated (none is issued yet)`, () => {
      expect(c.seatCityEn).toBe('Cairo');
      expect(c.seatCityAr).toBe('القاهرة');
      expect(Object.keys(c).filter((k) => /regist|tax|vat|cr[A-Z_]|commercial|licen[cs]e/i.test(k)).sort()).toEqual(
        ['registerNumber', 'registerOfficeAr', 'registerOfficeEn', 'registeredOn'],
      );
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
    [/\bEbda Studio\b/, 'the English legal name belongs only in the legalNameEn and legalFullNameEn values; copy uses the brand "Ebda AI Studio"'],
    [/شركة شخص واحد محدودة المسؤولية|شركة الشخص الواحد/, 'the legal form is spelled as the contract spells it'],
    [/Ebda AI Studio (?:LLC|Ltd|Limited|Inc)\b/, 'the brand is not a legal entity'],
  ];
  const files = [
    ...walk(join(ROOT, 'packages/foundation/src')),
    ...walk(join(ROOT, 'legal')),
  ].filter((f) => /\.(ts|md)$/.test(f) && !f.endsWith('legal-identity-guard.test.ts'));
  it('scans the shipped sources', () => expect(files.length).toBeGreaterThan(20));
  // The two value lines that carry the registered English name are the only places it may be written.
  const LEGAL_EN_VALUE_LINES = /^\s*(?:legalNameEn: 'Ebda Studio'|legalFullNameEn: 'Ebda Studio, One-Person Limited Liability Company'),$/gm;
  const scanned = (f: string) => {
    const text = readFileSync(f, 'utf8');
    return /packages\/foundation\/src\/(brand|facts)\.ts$/.test(f) ? text.replace(LEGAL_EN_VALUE_LINES, '') : text;
  };
  for (const [re, why] of FORBIDDEN)
    it(`forbids ${re} (${why})`, () => {
      const hits = files.filter((f) => re.test(scanned(f))).map((f) => f.slice(ROOT.length + 1));
      expect(hits).toEqual([]);
    });
});

describe('only the real commercial register number is printed, and no tax number at all', () => {
  const NEAR = (words: string) => new RegExp(`(?:${words})[^\\n]{0,60}?(?<!\\d)(\\d{4,})`, 'gi');
  const REGISTER_RE = () => NEAR('commercial (?:register|registration)|سجل تجاري|السجل التجاري');
  const TAX_RE = () => NEAR('tax (?:card|id|number|registration)|البطاقة الضريبية|بطاقة ضريبية|رقم ضريبي|الرقم الضريبي');
  const wrongRegister = (text: string) => [...text.matchAll(REGISTER_RE())].map((m) => m[1]).filter((n) => n !== REGISTER.registerNumber);
  const files = [...walk(join(ROOT, 'legal')), ...walk(join(ROOT, 'packages/foundation/src'))].filter(
    (f) => /\.(ts|md)$/.test(f) && !f.endsWith('legal-identity-guard.test.ts')
  );
  it('no other register number', () => {
    const hits = files.filter((f) => wrongRegister(readFileSync(f, 'utf8')).length > 0).map((f) => f.slice(ROOT.length + 1));
    expect(hits).toEqual([]);
  });
  it('no tax number', () => {
    const hits = files.filter((f) => TAX_RE().test(readFileSync(f, 'utf8'))).map((f) => f.slice(ROOT.length + 1));
    expect(hits).toEqual([]);
  });
  it('the guard bites', () => {
    expect(wrongRegister('Commercial register no. 999999')).toEqual(['999999']);
    expect(wrongRegister('سجل تجاري رقم 322004')).toEqual([]);
    expect(TAX_RE().test('الرقم الضريبي 123456789')).toBe(true);
    expect(TAX_RE().test('Tax card no. 322004')).toBe(true);
  });
});

describe('the Chat legal documents name the legal entity as the contracting party', () => {
  // The Chat documents are byte-pinned across repos and approved by counsel: the ENGLISH ones keep the wording from before the register
  // (the Arabic legal name) until counsel approves the change to the registered English name. Delete this constant then.
  const EN_PARTY_AWAITING_COUNSEL = `${LEGAL_NAME_AR}, ${LEGAL_FORM_EN}`;
  const docs = ['terms', 'privacy', 'dpa'].flatMap((d) => [`ar/whatsapp-${d}.md`, `en/whatsapp-${d}.md`]);
  for (const f of docs)
    it(`${f} identifies the company with its legal name and form, and the brand only as "known as"`, () => {
      const text = readFileSync(join(ROOT, 'legal/whatsapp', f), 'utf8');
      const ar = f.startsWith('ar/');
      expect(text).toContain(ar ? `${EBDA.company.legalFullNameAr}، المعروفة باسم ${EBDA.nameAr}` : `${EN_PARTY_AWAITING_COUNSEL}, trading as ${EBDA.name}`);
      expect(text).toContain(ar ? `ومقرها ${EBDA.company.seatCityAr}، مصر` : `based in ${EBDA.company.seatCityEn}, Egypt`);
    });
});
