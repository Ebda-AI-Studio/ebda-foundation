import { describe, expect, it } from 'vitest';
import { selectTools } from './select-tools';
import type { RegistryCap, RegistryView, SchemaLike, ToolSpec } from '../types';

const any: SchemaLike<unknown> = { safeParse: (x) => ({ success: true, data: x }) };
const cap = (id: string, titleAr: string, titleEn: string, examples: string[], over: Partial<RegistryCap> = {}): RegistryCap => ({ id, version: 1, status: 'live', policy: 'preview', undo: 'reversible', title: { ar: titleAr, en: titleEn }, appPaths: [], uiLabels: { ar: [titleAr], en: [titleEn] }, helpArticle: null, examples, area: 'x', ...over });
const tool = (name: string, capabilityId: string, description: string, policy: ToolSpec['policy'] = 'preview'): ToolSpec => ({ name, capabilityId, description, args: any, jsonSchema: { type: 'object' }, policy, undo: 'reversible', resultTrust: 'store-data' });
const view = (caps: RegistryCap[]): RegistryView => ({ caps: new Map(caps.map((c) => [c.id, c])), byAppPath: () => undefined });

const base = [
  cap('marketing.coupons', 'الكوبونات والخصومات', 'Coupons', ['ازاي اعمل خصم على المنتجات', 'how do I add a discount coupon']),
  cap('catalog.bulk-price', 'تعديل الأسعار بالجملة', 'Bulk price edit', ['عايز اغير سعر كل المنتجات']),
  cap('orders.list', 'الطلبات', 'Orders', ['فين طلباتي', 'where are my orders'], { policy: 'free' }),
  cap('assistant.help', 'مساعدة', 'Help', [], { policy: 'free' }),
  cap('assistant.where', 'وريني فين', 'Show me where', [], { policy: 'free' }),
];
const tools = [
  tool('create_coupon', 'marketing.coupons', 'Create a discount coupon for products'),
  tool('bulk_price', 'catalog.bulk-price', 'Change prices of many products'),
  tool('list_orders', 'orders.list', 'List recent orders', 'free'),
  tool('help_search', 'assistant.help', 'Search help articles', 'free'),
  tool('show_me_where', 'assistant.where', 'Link to a screen', 'free'),
];
const o = { mode: 'act' as const, untrustedInContext: false };

describe('selectTools', () => {
  it('"عايز أعمل خصم ١٠٪ على العبايات" ranks create_coupon first among scored tools', () => {
    const out = selectTools('عايز أعمل خصم ١٠٪ على العبايات', tools, view(base), o).map((t) => t.name);
    expect(out.filter((n) => !['help_search', 'show_me_where'].includes(n))[0]).toBe('create_coupon');
  });
  it('franco query ranks the same way', () => {
    const out = selectTools('3ayez a3ml coupon discount', tools, view(base), o).map((t) => t.name);
    expect(out.filter((n) => !['help_search', 'show_me_where'].includes(n))[0]).toBe('create_coupon');
  });
  it('always tools are offered even with no lexical match', () => {
    const out = selectTools('zzz qqq', tools, view(base), o).map((t) => t.name);
    expect(out).toContain('help_search');
    expect(out).toContain('show_me_where');
  });
  it('never returns more than 15 with 60 candidates', () => {
    const caps = Array.from({ length: 60 }, (_, i) => cap(`a.c${i}`, `منتج ${i}`, `Product ${i}`, ['خصم منتج']));
    const many = caps.map((c, i) => tool(`t${i}`, c.id, 'product discount'));
    expect(selectTools('خصم منتج', many, view(caps), o).length).toBeLessThanOrEqual(15);
    expect(selectTools('خصم منتج', many, view(caps), { ...o, max: 99 }).length).toBeLessThanOrEqual(15);
  });
  it('planned and in-pr capability tools are never offered', () => {
    const reg = view([...base, cap('x.planned', 'خصم', 'Discount', ['خصم'], { status: 'planned' })]);
    const out = selectTools('خصم', [...tools, tool('planned_tool', 'x.planned', 'discount')], reg, o).map((t) => t.name);
    expect(out).not.toContain('planned_tool');
  });
  it('a forbidden capability tool is never offered', () => {
    const reg = view([...base, cap('x.forb', 'خصم', 'Discount', ['خصم'], { policy: 'forbidden' })]);
    expect(selectTools('خصم', [...tools, tool('forb_tool', 'x.forb', 'discount')], reg, o).map((t) => t.name)).not.toContain('forb_tool');
  });
  it('a tool whose capability is not in the registry is never offered', () => {
    expect(selectTools('خصم', [tool('ghost', 'nope.cap', 'discount')], view(base), o)).toEqual([]);
  });
  it('a killed tool is not offered', () => {
    const out = selectTools('خصم', tools, view(base), { ...o, killed: new Set(['create_coupon']) }).map((t) => t.name);
    expect(out).not.toContain('create_coupon');
  });
  it('answer-only mode offers only free tools', () => {
    const out = selectTools('خصم طلبات', tools, view(base), { ...o, mode: 'answer-only' });
    expect(out.length).toBeGreaterThan(0);
    for (const t of out) expect(t.policy).toBe('free');
  });
  it('mode off offers nothing', () => {
    expect(selectTools('خصم', tools, view(base), { ...o, mode: 'off' })).toEqual([]);
  });
  it('untrusted content keeps free + always', () => {
    const out = selectTools('خصم طلبات', tools, view(base), { ...o, untrustedInContext: true });
    for (const t of out) expect(t.policy).toBe('free');
    expect(out.map((t) => t.name)).toContain('help_search');
  });
  it('vector scores lift a tool the lexicon missed', () => {
    const out = selectTools('qqq', tools, view(base), { ...o, vectorScores: new Map([['bulk_price', 0.9]]) }).map((t) => t.name);
    expect(out[0]).toBe('bulk_price');
  });

  describe('follow-up replies and paired tools', () => {
    const ask = ['عايز اغير سعر المنتج'];
    const named = (q: string, extra: Partial<Parameters<typeof selectTools>[3]> = {}) => selectTools(q, tools, view(base), { ...o, ...extra }).map((t) => t.name);
    for (const reply of ['الاول', 'the first one', 'el awel', '2', 'خاتم سادة']) {
      it(`"${reply}" after the question still gets the tools of the question it answers`, () => {
        expect(named(reply)).not.toContain('bulk_price');
        expect(named(reply, { context: ask })).toContain('bulk_price');
      });
    }
    it('without earlier merchant messages a short reply gets no change tool: nothing offered before is renewed', () => {
      expect(named('الاول')).not.toContain('bulk_price');
      expect(named('الاول', { context: [] })).not.toContain('bulk_price');
    });
    it('the current message outranks the earlier ones', () => {
      const out = named('خصم كوبون', { context: ['عايز اغير سعر كل المنتجات'] }).filter((n) => !['help_search', 'show_me_where'].includes(n));
      expect(out[0]).toBe('create_coupon');
    });
    it('context never lifts the limits: policy classes, kill list, answer-only and the 15 cap all stay', () => {
      const ctxo = { context: ['عايز اغير سعر كل المنتجات'] };
      expect(named('الاول', { ...ctxo, killed: new Set(['bulk_price']) })).not.toContain('bulk_price');
      expect(named('الاول', { ...ctxo, mode: 'answer-only' })).not.toContain('bulk_price');
      expect(named('الاول', { ...ctxo, untrustedInContext: true })).not.toContain('bulk_price');
      const caps = Array.from({ length: 60 }, (_, i) => cap(`a.c${i}`, `منتج ${i}`, `Product ${i}`, ['خصم منتج']));
      const many = caps.map((c, i) => tool(`t${i}`, c.id, 'product discount'));
      expect(selectTools('الاول', many, view(caps), { ...o, max: 99, context: ['خصم منتج'] }).length).toBeLessThanOrEqual(15);
    });
    const pair = (): ToolSpec[] => [
      { ...tool('find_product', 'orders.list', 'Find a product by name', 'free'), pairsWith: ['change_price'] },
      tool('change_price', 'catalog.bulk-price', 'Change the price of one product'),
      tool('help_search', 'assistant.help', 'Search help articles', 'free'),
      tool('show_me_where', 'assistant.where', 'Link to a screen', 'free'),
    ];
    it('a find tool and the change tool it serves are offered together, whichever one matched', () => {
      expect(selectTools('فين طلباتي', pair(), view(base), o).map((t) => t.name)).toContain('change_price');
      expect(selectTools('Change the price', pair(), view(base), o).map((t) => t.name)).toContain('find_product');
    });
    it('pairing never offers a tool the policy filters drop', () => {
      expect(selectTools('فين طلباتي', pair(), view(base), { ...o, mode: 'answer-only' }).map((t) => t.name)).not.toContain('change_price');
      expect(selectTools('فين طلباتي', pair(), view(base), { ...o, killed: new Set(['change_price']) }).map((t) => t.name)).not.toContain('change_price');
      expect(selectTools('فين طلباتي', pair(), view(base), { ...o, untrustedInContext: true }).map((t) => t.name)).not.toContain('change_price');
    });
    it('a group that does not fit whole is cut down to the matched tool while a slot is free, never dropped', () => {
      const names = ['a0', 'a1', 'a2', 'b0', 'b1', 'b2', 'c0'];
      const caps = names.map((n) => cap(`h.${n}`, `منتج ${n}`, `Product ${n}`, ['خصم منتج']));
      const pairs: Record<string, string[]> = { a0: ['a1', 'a2'], b0: ['b1', 'b2'] };
      const set: ToolSpec[] = names.map((n, i) => ({ ...tool(n, caps[i]!.id, 'product discount'), ...(pairs[n] ? { pairsWith: pairs[n] } : {}) }));
      const out = selectTools('خصم منتج', set, view(caps), { ...o, max: 4, always: [] }).map((t) => t.name);
      expect(out).toHaveLength(4);
      expect(out).toContain('b0'); // its group of three does not fit after the first group, so it comes alone
      expect(out).not.toContain('c0');
    });
    it('paired groups keep the cap: never more than max, and a pair that fits travels together', () => {
      const caps = Array.from({ length: 20 }, (_, i) => cap(`g.c${i}`, `منتج ${i}`, `Product ${i}`, ['خصم منتج']));
      const many = caps.map((c, i) => ({ ...tool(`t${i}`, c.id, 'product discount'), ...(i % 2 === 0 ? { pairsWith: [`t${i + 1}`] } : {}) }));
      const out = selectTools('خصم منتج', many, view(caps), o).map((t) => t.name);
      expect(out.length).toBeLessThanOrEqual(15);
      const alone = out.filter((n) => { const i = Number(n.slice(1)); return !out.includes(`t${i % 2 ? i - 1 : i + 1}`); });
      expect(alone.length).toBeLessThanOrEqual(1); // only the last free slot may take a tool without its partner
    });
  });
  it('of two equal scores the screen named for the asked action comes first, not the alphabet (store row 3673)', () => {
    const caps = view([
      cap('orders.cancel', 'إلغاء طلب', 'Cancel an order', [], { policy: 'free' }),
      cap('stock.backorders', 'الطلبات المتأخرة', 'Backorders', [], { policy: 'free' }),
    ]);
    // both match "cancel" once through their description, so the scores are equal; by name "backorders_list" sorts first
    const two = [
      tool('backorders_list', 'stock.backorders', 'cancel a waiting item', 'free'),
      tool('orders_cancel_guide', 'orders.cancel', 'where to do it', 'free'),
    ];
    const out = selectTools('cancel', two, caps, o).map((t) => t.name);
    expect(out).toEqual(['orders_cancel_guide', 'backorders_list']);
  });
  it('the same in Arabic: «إلغاء طلب» offers the cancel screen before «الطلبات المتأخرة» (store row 3673)', () => {
    const caps = view([
      cap('orders.cancel', 'إلغاء طلب', 'Cancel an order', [], { policy: 'free' }),
      cap('stock.backorders', 'الطلبات المتأخرة', 'Backorders', [], { policy: 'free' }),
    ]);
    // the backorders tool also says «إلغاء» in its description, so both score 2 and only the title words tell them apart
    const two = [
      tool('backorders_list', 'stock.backorders', 'إلغاء عنصر منتظر', 'free'),
      tool('orders_cancel_guide', 'orders.cancel', 'فين اعمل ده', 'free'),
    ];
    const out = selectTools('إلغاء طلب', two, caps, o).map((t) => t.name);
    expect(out).toEqual(['orders_cancel_guide', 'backorders_list']);
  });
});

// Which action words may take a tool OUT of the offer (measured on the Chat and Store question sets).
describe('selectTools: a verb may drop a tool only when it is a quantity word or "show"', () => {
  const caps = view([
    cap('app.language', 'تبديل عربي وإنجليزي', 'Switch between Arabic and English', ['How do I change the app language?']),
    cap('app.settings', 'إعدادات التطبيق', 'App settings', []),
    cap('catalog.bulk', 'تعديل جماعي للمنتجات', 'Bulk edit products', ['زود الاسعار 10%']),
    cap('product.price', 'الأسعار', 'Product price', []),
    cap('stock.adjust', 'المخزون', 'Stock', ['زود المخزون']),
    cap('contacts.list', 'قائمة العملاء', 'Customers list', [], { policy: 'free' }),
    cap('reports.show', 'التقارير', 'Reports', [], { policy: 'free' }),
  ]);
  const list = [
    tool('access_language', 'app.language', 'Change the language of the screens'),
    tool('app_settings', 'app.settings', 'App settings'),
    tool('products_bulk_update', 'catalog.bulk', 'Change many products at once'),
    tool('price_update', 'product.price', 'سعر المنتج والاسعار'),
    tool('inventory_adjust', 'stock.adjust', 'زود المخزون raise the stock'),
    tool('contacts_list', 'contacts.list', 'Find a customer', 'free'),
    tool('reports_show', 'reports.show', 'show the numbers', 'free'),
  ];
  const offered = (q: string) => selectTools(q, list, caps, o).map((t) => t.name);

  it('a general word ("change") drops nothing', () => {
    expect(offered('How do I change the app language?')).toContain('access_language');
  });
  it('a screen whose own example says the verb about the noun stays: «زود الاسعار 10%»', () => {
    const out = offered('زود الاسعار 10%');
    expect(out).toContain('products_bulk_update');
    expect(out).not.toContain('inventory_adjust');
  });
  it('"show" still drops a tool reached only through it', () => {
    const out = offered('show me the customers');
    expect(out).toContain('contacts_list');
    expect(out).not.toContain('reports_show');
  });
});
