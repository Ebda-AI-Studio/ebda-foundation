import { describe, expect, it } from 'vitest';
import { asksForChange } from './change-verbs';

const CHANGES: string[] = [
  'rename the product', 'change the price of the black abaya to 300', 'delete the second product', 'please add a coupon for 10%', 'the black abaya, call it Layla',
  'hide this product from the store', 'cancel the first order', 'apply a discount on all scarves', 'refund order 1042', 'turn off the shop for today',
  'عايز اغير اسم المنتج', 'امسح المنتج التاني', 'ضيف كوبون خصم ١٠٪', 'عدل سعر العباية السودا', 'هغير الوصف بتاع المنتج',
  'الغي الطلب الاول', 'خلي الاسم ليلى', 'اخفي المنتج ده من المتجر', 'اعمل خصم على كل الطرح', 'ابعت رسالة للعميل',
  '3ayez aghayar esm el montag', 'emsa7 el montag el tany', 'a3adel el se3r', 'e7zef el talab', 'ghayar el esm le Layla',
  'shil el montag da', 'fa33al el coupon',
];
const QUESTIONS: string[] = [
  'what is the price of the second product', 'where are my orders', 'who are my best customers', 'what did the customer write in the second order', 'how many orders came today',
  'which products are out of stock', 'is the first order paid', 'show me the details of the third one', 'what is the status of order 1042', 'tell me more about it',
  'كام سعر المنتج التاني', 'فين الطلبات بتاعتي', 'مين اكتر عميل اشترى', 'الطلب التاني فيه ايه', 'عنوان العميل ده ايه',
  'كام طلب جه النهارده', 'ايه المنتجات اللي خلصت', 'الطلب الاول اتدفع', 'تفاصيل اكتر عن المنتج', 'ايه حالة الطلب ده',
  'fein el talabat', 'kam talab gih el naharda', 'el se3r kam', 'meen aktar 3ameel', 'ezzay ashoof el montagat',
  'el talab el tany feeh eh', 'different colours available',
];

describe('asksForChange (a change verb, never a shared noun)', () => {
  it('the table holds at least 40 sentences, half of them questions', () => {
    expect(CHANGES.length + QUESTIONS.length).toBeGreaterThanOrEqual(40);
    expect(QUESTIONS.length).toBeGreaterThanOrEqual((CHANGES.length + QUESTIONS.length) / 2 - 1);
  });
  for (const s of CHANGES) it(`change: ${s}`, () => expect(asksForChange(s)).toBe(true));
  for (const s of QUESTIONS) it(`question: ${s}`, () => expect(asksForChange(s)).toBe(false));
  it('an empty message asks for nothing', () => expect(asksForChange('')).toBe(false));
});
