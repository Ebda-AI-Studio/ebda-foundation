import { describe, expect, it } from 'vitest';
import { asksForChange } from './change-verbs';

const CHANGES: string[] = [
  'rename the product', 'change the price of the black abaya to 300', 'delete the second product', 'please add a coupon for 10%', 'the black abaya, call it Layla',
  'hide this product from the store', 'cancel the first order', 'apply a discount on all scarves', 'refund order 1042', 'turn off the shop for today',
  'عايز اغير اسم المنتج', 'امسح المنتج التاني', 'ضيف كوبون خصم ١٠٪', 'عدل سعر العباية السودا', 'هغير الوصف بتاع المنتج',
  'الغي الطلب الاول', 'خلي الاسم ليلى', 'اخفي المنتج ده من المتجر', 'اعمل خصم على كل الطرح', 'ابعت رسالة للعميل',
  '3ayez aghayar esm el montag', 'emsa7 el montag el tany', 'a3adel el se3r', 'e7zef el talab', 'ghayar el esm le Layla',
  'shil el montag da', 'fa33al el coupon',
  'make the plain ring 650', 'put the ring at 650', 'drop the price to 500', 'set the price of the ring to 650', 'bring back the old price',
  'restore the old price', 'reset the stock to 20', 'raise the price by 10%', 'unpublish the black abaya', 'replace the photo of the ring',
  '5aly se3r el 5atem 650', 'khally el se3r 650', 'e3mel 5asm 10%', 'el8y el order', 'nazzel el se3r', 'erfa3 el se3r',
  'rag3 el se3r el adeem', '7ot 5asm 20%', 'wa22af el montag', 'khaly el esm Layla', 'e3mel coupon gedeed', 'a8ayar el wasf',
  'نزّل السعر ل 500', 'خلّي الخاتم بـ 650', 'حط خصم', 'وقّف المنتج', 'رجّع السعر القديم', 'غيَّر اسم المنتج', 'عدِّل الوصف', 'احذِف الطلب',
  'ارفع السعر ١٠٪', 'نزل الكمية لـ 20', 'ارجع السعر زي ما كان', 'حطلي كوبون ١٠٪', 'اعملّي خصم على الخاتم', 'وقف الكوبون', 'خلي السعر 500',
];
const QUESTIONS: string[] = [
  'what is the price of the second product', 'where are my orders', 'who are my best customers', 'what did the customer write in the second order', 'how many orders came today',
  'which products are out of stock', 'is the first order paid', 'show me the details of the third one', 'what is the status of order 1042', 'tell me more about it',
  'كام سعر المنتج التاني', 'فين الطلبات بتاعتي', 'مين اكتر عميل اشترى', 'الطلب التاني فيه ايه', 'عنوان العميل ده ايه',
  'كام طلب جه النهارده', 'ايه المنتجات اللي خلصت', 'الطلب الاول اتدفع', 'تفاصيل اكتر عن المنتج', 'ايه حالة الطلب ده',
  'fein el talabat', 'kam talab gih el naharda', 'el se3r kam', 'meen aktar 3ameel', 'ezzay ashoof el montagat',
  'el talab el tany feeh eh', 'different colours available',
  'how do I make a coupon?', 'how to put a discount on the ring', 'how can I change the price', 'how would I drop the price', 'how should I reset the stock',
  'what is the price of the plain ring', 'did the order arrive', 'what is the old price', 'which products have a discount', 'when was the ring last sold',
  'ezay a3mel 5asm?', 'ezay a8ayar el se3r', 'ezzay e3mel coupon', 'izay a7ot 5asm', 'kam se3r el 5atem', 'el se3r el adeem kan kam',
  'fein el 5asm', 'meen eshtara el 5atem', 'el order wasal wala la', 'eh el montagat el gedeeda',
  'إزاي أعمل كوبون؟', 'ازاي اغير سعر المنتج', 'كيف احذف طلب', 'ازاي ارجع السعر القديم', 'ازاي اوقف المنتج',
  'كام سعر الخاتم السادة', 'ايه السعر القديم', 'فين الخصومات', 'مين اشترى الخاتم', 'الطلب وصل ولا لسه', 'ايه اخر طلب جه', 'كام الكمية المتاحة',
  'what is the stock of the ring', 'is the black abaya visible', 'tell me the price of the scarf', 'ايه سعر الطرحة', 'الخاتم متاح ولا لا',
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
