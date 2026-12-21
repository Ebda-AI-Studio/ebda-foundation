/**
 * Tool-selection coverage (store row 760 + the FOUND row "tool-selection coverage gap").
 * The assistant offers the model at most 15 tools per turn (MAX_TOOLS), chosen by selectTools. A real merchant request must still
 * get the tool that does the job inside that cut. This table runs ~25 real merchant requests (English and Egyptian Arabic)
 * against a snapshot of the real Store registry: every live tool with its capability title and example questions (select-tools.fixture.json).
 * Refresh the snapshot when the Store adds tools; a request whose tool falls out of the 15 fails here, not in front of a merchant.
 */
import { describe, expect, it } from 'vitest';
import fixture from './select-tools.fixture.json';
import { MAX_TOOLS, selectTools } from './select-tools';
import type { RegistryCap, RegistryView, SchemaLike, ToolSpec } from '../types';

const any: SchemaLike<unknown> = { safeParse: (x) => ({ success: true, data: x }) };

interface FixtureCap {
  id: string;
  status: string;
  policy: string;
  titleAr: string;
  titleEn: string;
  questions: string[];
}
interface FixtureTool {
  name: string;
  capabilityId: string;
  description: string;
  policy: string;
}

const toCap = (c: FixtureCap): RegistryCap => ({
  id: c.id,
  version: 1,
  status: c.status as RegistryCap['status'],
  policy: c.policy as RegistryCap['policy'],
  undo: 'reversible',
  title: { ar: c.titleAr, en: c.titleEn },
  appPaths: [],
  uiLabels: { ar: [c.titleAr], en: [c.titleEn] },
  helpArticle: null,
  examples: c.questions,
  area: 'x',
});
const toTool = (t: FixtureTool): ToolSpec => ({
  name: t.name,
  capabilityId: t.capabilityId,
  description: t.description,
  args: any,
  jsonSchema: { type: 'object' },
  policy: t.policy as ToolSpec['policy'],
  undo: 'reversible',
  resultTrust: 'store-data',
});

const caps = (fixture.caps as FixtureCap[]).map(toCap);
const helpCap: RegistryCap = toCap({ id: 'assistant.help', status: 'live', policy: 'free', titleAr: 'مساعدة', titleEn: 'Help', questions: [] });
const whereCap: RegistryCap = toCap({ id: 'assistant.where', status: 'live', policy: 'free', titleAr: 'وريني فين', titleEn: 'Show me where', questions: [] });
const allCaps = [...caps, helpCap, whereCap];
const registry: RegistryView = { caps: new Map(allCaps.map((c) => [c.id, c])), byAppPath: () => undefined };
const tools: ToolSpec[] = [
  ...(fixture.tools as FixtureTool[]).map(toTool),
  toTool({ name: 'help_search', capabilityId: 'assistant.help', description: 'Search help articles', policy: 'free' }),
  toTool({ name: 'show_me_where', capabilityId: 'assistant.where', description: 'Link to a screen', policy: 'free' }),
];

const offered = (q: string, context?: string[]): string[] =>
  selectTools(q, tools, registry, { mode: 'act', untrustedInContext: false, context }).map((t) => t.name);

// [what the merchant types, the tool that does the job]
const REQUESTS: Array<[string, string]> = [
  // cancel an order
  ['cancel order 1042', 'order_cancel'],
  ['الغي الاوردر ده', 'order_cancel'],
  ['العميل عايز يلغي الطلب', 'order_cancel'],
  // raise or set stock (row 760: Amelia, "21k gold ring")
  ['raise stock by 1 for 21k gold ring', 'inventory_adjust'],
  ['زوّد مخزون خاتم دهب 21 بواحد', 'inventory_adjust'],
  ['set the stock of 21k gold ring — QA test to 11', 'inventory_adjust'],
  ['add 1 to the stock of the 21k gold ring', 'inventory_adjust'],
  ['how many left? change the stock of silver bracelet to 8', 'inventory_adjust'],
  // refund
  ['refund this order to the customer', 'order_refund'],
  ['رجّع فلوس الاوردر ده للعميل', 'order_refund'],
  // change a price / edit a product
  ["change the price of the 21k gold ring to 4500", 'product_update_fields'],
  ['غير سعر المنتج ده', 'product_update_fields'],
  // add a product
  ['add a new product', 'product_create'],
  ['عايز اضيف منتج بسعر 250 جنيه', 'product_create'],
  // shipping rate
  ['set free shipping over 1000 EGP', 'shipping_rate_set'],
  ['غيّر سعر الشحن للقاهرة', 'shipping_rate_set'],
  // coupon
  ['create a 10% coupon', 'coupon_create'],
  ['اعمل كوبون خصم 10%', 'coupon_create'],
  // order status
  ['mark the order as shipped', 'order_set_status'],
  ['اشحن الاوردر', 'order_set_status'],
  // hide a product
  ['hide this product from the store', 'product_set_status'],
  ['اخفي المنتج ده', 'product_set_status'],
  // read: delivery rates, recent orders
  ['what are my delivery rates', 'delivery_rates'],
  ['show my recent orders', 'list_orders'],
  // returns
  ['approve the return', 'return_approve'],
  ['اقبل المرتجع', 'return_approve'],
];

describe('selectTools coverage: a real merchant request keeps the tool that does the job inside the cap', () => {
  it('the snapshot is the real registry size, so the 15-tool cut is a real cut', () => {
    expect(tools.length).toBeGreaterThan(100);
    expect(MAX_TOOLS).toBe(15);
  });

  it('the snapshot holds no extraction slip: a snake_case name, a real description, no unresolved ${placeholder}, a known capability', () => {
    const capIds = new Set(allCaps.map((c) => c.id));
    const bad = (fixture.tools as FixtureTool[])
      .filter(
        (t) =>
          !/^[a-z][a-z0-9_]{3,63}$/.test(t.name) ||
          t.description.length < 20 ||
          /\$\{|^(true|false|null|undefined)$/.test(t.description) ||
          !capIds.has(t.capabilityId),
      )
      .map((t) => t.name);
    expect(bad).toEqual([]);
  });

  it.each(REQUESTS)('%s -> %s', (question, expected) => {
    const out = offered(question);
    expect(out.length).toBeLessThanOrEqual(MAX_TOOLS);
    expect(out).toContain(expected);
  });

  it('every expected tool exists in the snapshot (a typo in the table cannot pass by accident)', () => {
    const names = new Set(tools.map((t) => t.name));
    expect(REQUESTS.map(([, t]) => t).filter((t) => !names.has(t))).toEqual([]);
  });
});
