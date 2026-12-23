import { describe, expect, it } from 'vitest';
import { BARE_AR, BARE_EN, EBDA, brandName } from './brand';

describe('brand', () => {
  it('names by locale', () => {
    expect(brandName('ar-EG')).toBe(EBDA.nameAr);
    expect(brandName('en')).toBe('Ebda AI Studio');
    expect(brandName(null)).toBe('Ebda AI Studio');
  });
  it('the Arabic company name is «ابدأ ستوديو للذكاء الاصطناعي», in full (NAME-AR-FINAL-1223)', () => {
    expect([EBDA.nameAr, EBDA.company.shortNameAr, brandName('ar')]).toEqual(['ابدأ ستوديو للذكاء الاصطناعي', 'ابدأ ستوديو للذكاء الاصطناعي', 'ابدأ ستوديو للذكاء الاصطناعي']);
  });
  it('every product is "Ebda <Product>" and never bare', () => {
    for (const p of Object.values(EBDA.products)) {
      expect(p.nameEn).toMatch(/^Ebda \S/);
      expect(BARE_EN.test(p.nameEn)).toBe(false);
    }
  });
  it('the chat product is Ebda Chat (technical key stays `whatsapp`)', () => {
    expect(EBDA.products.whatsapp).toEqual({ nameEn: 'Ebda Chat', nameAr: 'ابدأ شات' });
  });
  it('the bare-Ebda guards fire on bare names and allow product names', () => {
    expect(BARE_EN.test('Welcome to Ebda')).toBe(true);
    expect(BARE_EN.test('Ebda Chat and Ebda AI Studio')).toBe(false);
    expect(BARE_EN.test('Ebda WhatsApp')).toBe(true); // CHAT-FDN: the product is Ebda Chat; the old name is a bare-name violation
    expect(BARE_EN.test('X-Ebda-Signature')).toBe(false);
    expect(BARE_AR.test('مرحبا في إبدا')).toBe(true);
    expect(BARE_AR.test('إبدأ ستور')).toBe(false);
    expect(BARE_AR.test('إبدأ شات')).toBe(false);
    expect(BARE_AR.test('ابدأ الآن')).toBe(false);
  });
  it('social: six official accounts, https, the ebdaaistudio handle, unique ids', () => {
    const { handle, accounts } = EBDA.social;
    expect(handle).toBe('ebdaaistudio');
    expect(accounts.map((a) => a.id)).toEqual(['instagram', 'facebook', 'tiktok', 'linkedin', 'youtube', 'whatsapp']);
    for (const a of accounts) expect(new URL(a.url).protocol, a.id).toBe('https:');
    expect(accounts.find((a) => a.id === 'facebook')?.url).toBe(`https://www.facebook.com/${handle}`);
    expect(accounts.find((a) => a.id === 'youtube')?.url).toBe('https://www.youtube.com/@EbdaAIStudio');
    expect(accounts.find((a) => a.id === 'tiktok')?.url).toContain(`/@${handle}`);
    // Meta closed instagram.com/ebdaaistudio; the new account is ebdaai.studio (dot). ebdaai_studio (underscore) is a third party.
    expect(accounts.find((a) => a.id === 'instagram')?.url).toBe('https://www.instagram.com/ebdaai.studio/');
    expect(JSON.stringify(accounts)).not.toMatch(/instagram\.com\/ebdaaistudio|ebdaai_studio/);
    expect(new Set(accounts.map((a) => a.url)).size).toBe(accounts.length);
  });
});
