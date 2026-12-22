import { describe, expect, it } from 'vitest';
import { BARE_EN, EBDA } from './brand';
import { FACTS, factTokens, hostUrl, probedHosts, publicProducts, renderFacts } from './facts';

describe('facts', () => {
  it('agrees with EBDA on every shared field', () => {
    expect(FACTS.company.legalNameAr).toBe(EBDA.company.legalNameAr);
    expect(FACTS.company.legalNameEn).toBe(EBDA.company.legalNameEn);
    expect(FACTS.company.foundedOn).toBe(EBDA.company.foundedOn);
    for (const k of ['legalFullNameAr', 'legalFullNameEn', 'registerNumber', 'registerOfficeAr', 'registerOfficeEn', 'registeredOn', 'headOfficeAr', 'headOfficeEn'] as const)
      expect(FACTS.company[k], k).toBe(EBDA.company[k]);
    expect(FACTS.hosts.marketing.host).toBe(EBDA.domains.marketing);
    expect(FACTS.hosts.storeApp.host).toBe(EBDA.domains.storeApp);
    expect(FACTS.hosts.chatApi.host).toBe(EBDA.domains.whatsappApp);
    expect(FACTS.hosts.api.host).toBe(EBDA.domains.api);
    expect(FACTS.hosts.docs.host).toBe(EBDA.domains.docs);
    expect(FACTS.hosts.help.host).toBe(EBDA.domains.help);
    expect(FACTS.hosts.status.host).toBe(EBDA.domains.status);
    expect(FACTS.hosts.accounts.host).toBe(EBDA.domains.accounts);
    expect(FACTS.store.legacySuffix).toBe(EBDA.domains.storeSuffix);
    const store = FACTS.products.find((p) => p.id === 'store')!;
    const chat = FACTS.products.find((p) => p.id === 'chat')!;
    expect([store.nameEn, store.nameAr]).toEqual([EBDA.products.store.nameEn, EBDA.products.store.nameAr]);
    expect([chat.nameEn, chat.nameAr]).toEqual([EBDA.products.whatsapp.nameEn, EBDA.products.whatsapp.nameAr]);
  });
  it('the people-facing Chat host is chat.ebda.app and wa.ebda.app is API only (CHAT-HOST-1)', () => {
    expect(FACTS.hosts.chat.host).toBe('chat.ebda.app');
    expect(FACTS.hosts.chat.role).toBe('people');
    expect(FACTS.hosts.chatApi.role).toBe('api');
    expect(FACTS.products.find((p) => p.id === 'chat')!.host).toBe('chat');
  });
  it('every host id is unique and a bare hostname', () => {
    const hosts = Object.values(FACTS.hosts).map((h) => h.host);
    expect(new Set(hosts).size).toBe(hosts.length);
    for (const h of hosts) expect(h).toMatch(/^[a-z0-9.-]+\.[a-z]+$/);
    expect(hostUrl('chat')).toBe('https://chat.ebda.app');
  });
  it('probedHosts includes the company site and the chat host', () => {
    expect(probedHosts()).toEqual(expect.arrayContaining(['company', 'chat', 'marketing', 'api']));
    expect(probedHosts()).not.toContain('customDomainTarget');
  });
  it('every product is "Ebda <Product>", never bare', () => {
    for (const p of FACTS.products) {
      expect(p.nameEn).toMatch(/^Ebda \S/);
      // BARE_EN allows Store|Chat|AI Studio|CRM|ERP; an unannounced product joins that list in the Ruling that announces it.
      expect(BARE_EN.test(p.nameEn), p.id).toBe(false);
    }
  });
  it('live and the five coming-soon products are public, each with a blurb in both languages', () => {
    expect(publicProducts().map((p) => p.id)).toEqual(['store', 'chat', 'crm', 'erp', 'invites', 'ads', 'quote-studio']);
    for (const p of FACTS.products.filter((x) => x.announce)) {
      expect(p.blurbEn.length).toBeGreaterThan(0);
      expect(p.blurbAr.length).toBeGreaterThan(0);
    }
  });
  it('no blurb promises a time, and the Chat line cannot be read as "sell roses"', () => {
    for (const p of FACTS.products) {
      expect(p.blurbEn, p.id).not.toMatch(/minute|hour/i);
      expect(p.blurbAr, p.id).not.toMatch(/دقايق|دقائق|دقيقة|ساعة|بيع ورد/);
    }
  });
  it('the Chat line says it opens soon until a merchant can connect a number (CHAT-OPENS-SOON-1222)', () => {
    const chat = FACTS.products.find((p) => p.id === 'chat')!;
    expect(chat.blurbEn).toMatch(/opens soon/i);
    expect(chat.blurbAr).toContain('هيفتح قريب');
  });
  it('the three company-only service lines never appear in core', () => {
    expect(FACTS.services.core.map((s) => s.id)).toEqual(['software', 'ai', 'training']);
    expect(FACTS.services.lines.map((s) => s.id)).toEqual(['marketing', 'design', 'events']);
    for (const l of FACTS.services.lines) expect(l.surfaces).toEqual(['company']);
  });
  it('support: one working day for a person, the assistant any time', () => {
    expect(FACTS.support.humanReplyBusinessDays).toBe(1);
    expect(FACTS.support.assistantAnytime).toBe(true);
  });
  it('the Organization node is the company site', () => {
    expect(FACTS.company.organizationId).toBe(`${FACTS.company.url}/#organization`);
    expect(FACTS.company.url).toBe(hostUrl('company'));
  });
  it('tokens render, and an unknown token throws', () => {
    const t = factTokens();
    expect(renderFacts('Write to {{fact:contact.privacy}} on {{fact:host.chat}} for {{fact:trial.days}} days', t)).toBe(
      'Write to privacy@ebda.app on chat.ebda.app for 14 days',
    );
    expect(renderFacts('{{fact:store.example}}', t)).toBe('yourstore.ebda.app');
    expect(() => renderFacts('{{fact:nope}}', t)).toThrow(/unknown fact token "nope"/);
    expect(renderFacts('no tokens here', t)).toBe('no tokens here');
  });
  it('mutation: a duplicate host would be caught', () => {
    const hosts = [...Object.values(FACTS.hosts).map((h) => h.host), 'wa.ebda.app'];
    expect(new Set(hosts).size).not.toBe(hosts.length);
  });
});
