// qa-viewport unit tests that need no browser (redirect rule), plus the overflow self-check that does (QA_VIEWPORT_BROWSER=1).
import assert from 'node:assert';
import { hostAllowed, offListHosts, frameVerdict, measureFixture, requestVerdict, DECLINE_COOKIES_NAME, UNAVAILABLE_BUTTON_NAME, dismissCookieBanner, pickFirstInStockOption, withFixturePage, ADD_BUTTON_NAME, isCartAddRequest, cartAddVerdict, checkCartProduct, cartHostAllowed, Refused, MAX_CART_WRITES } from '../qa-viewport.mjs';

// --- the allow rules of the cart run (requestVerdict): read-only everywhere, one cart write during the add click on the QA store
const add = { cart: true, phase: 'add', writesLeft: MAX_CART_WRITES };
const A = 'https://ameliaaurum.com';
assert.equal(requestVerdict('GET', `${A}/cart`, {}).verdict, 'allow', 'a GET is always fine');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/items`, {}).verdict, 'block', 'no cart run: every POST is blocked');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/items`, { cart: true, phase: 'idle', writesLeft: 3 }).verdict, 'block', 'a cart POST outside the add click is blocked');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/items`, add).verdict, 'allow', 'the add-to-cart POST during the click is allowed');
assert.equal(requestVerdict('POST', 'https://api.ebda.app/api/v1/stores/s1/cart/items', add).verdict, 'allow', 'the store API on an allow-listed host is allowed');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/sync`, add).verdict, 'allow', 'the cart sync of the add is allowed');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/items`, { ...add, writesLeft: 0 }).verdict, 'block', 'at most a few cart writes');
assert.equal(requestVerdict('DELETE', `${A}/api/v1/stores/s1/cart/items`, add).verdict, 'block', 'only POST/PUT/PATCH');
assert.equal(requestVerdict('POST', 'https://evil.example/api/v1/stores/s1/cart/items', add).verdict, 'block', 'an off-list host is blocked');
assert.equal(requestVerdict('POST', `${A}/api/v1/stores/s1/cart/acknowledge-prices`, add).verdict, 'block', 'other cart endpoints are not allowed');
// no order is ever placed: checkout / order / payment requests are blocked in EVERY phase, even with the add gate open
for (const u of [`${A}/checkout`, `${A}/api/v1/stores/s1/checkout`, `${A}/api/v1/stores/s1/orders`, `${A}/api/v1/stores/s1/orders/create`, `${A}/api/v1/stores/s1/payments/intent`, `${A}/api/v1/stores/s1/checkout/cart/items`, `${A}/api/v1/stores/s1/cart/items/place-order`, `${A}/api/v1/stores/s1/cart/submit`])
  for (const m of ['POST', 'PUT', 'PATCH'])
    assert.equal(requestVerdict(m, u, add).verdict, 'block', `${m} ${u} must be blocked`);
assert.equal(requestVerdict('POST', `${A}/checkout`, { cart: true, phase: 'idle', writesLeft: 3 }).verdict, 'block', 'a checkout submit is blocked while idle too');
// --cart-product is only for the QA store, and only a plain product path
assert.equal(cartHostAllowed('ameliaaurum.com'), true);
assert.equal(cartHostAllowed('ameliaaurum.myebda.com'), true);
assert.equal(cartHostAllowed('amelia.myebda.com'), false, 'another storefront is not the QA store');
assert.equal(cartHostAllowed('ebda.app'), false);
assert.equal(checkCartProduct('/products/gold-ring', 'ameliaaurum.com'), '/products/gold-ring');
// a language prefix and an Arabic slug (real Ebda product paths), percent-encoded for the browser
const AR = '/ar/products/qa-منتج-اختبار';
const AR_ENC = '/ar/products/qa-%D9%85%D9%86%D8%AA%D8%AC-%D8%A7%D8%AE%D8%AA%D8%A8%D8%A7%D8%B1';
assert.equal(checkCartProduct(AR, 'ameliaaurum.com'), AR_ENC, 'an Arabic slug is accepted and encoded');
assert.equal(checkCartProduct(AR_ENC, 'ameliaaurum.com'), AR_ENC, 'an already-encoded path is not encoded twice');
assert.equal(checkCartProduct('/en/products/gold-ring', 'ameliaaurum.com'), '/en/products/gold-ring');
assert.equal(checkCartProduct('/products/منتج', 'ameliaaurum.myebda.com'), '/products/%D9%85%D9%86%D8%AA%D8%AC', 'no prefix, Arabic slug');
assert.equal(checkCartProduct('/ar/products/x', 'ameliaaurum.com'), '/ar/products/x');
for (const bad of ['/ar', '/ar/', '/ar/products/../x', '/ar/products/%2e%2e/x', '/ar/products/a%2Fb', '/ar/products/x?a=1', '/ar/products/x#y', '/ar/products/a\\b', '/ar/products/a%0Ab', '/ar/products/%E0%A4', '/fr/..', '//evil.example/ar/x'])
  assert.throws(() => checkCartProduct(bad, 'ameliaaurum.com'), Refused, `refused: ${bad}`);
assert.throws(() => checkCartProduct(AR, 'ebda.app'), Refused, 'an Arabic path on another host is still refused');
assert.throws(() => checkCartProduct(AR, 'amelia.myebda.com'), Refused);
assert.throws(() => checkCartProduct('/products/x', 'ebda.app'), Refused, 'another host is refused');
assert.throws(() => checkCartProduct('/products/x', 'shop.myebda.com'), Refused);
for (const bad of ['products/x', '//evil.example/x', '/../x', '/products/x?add=1', 'https://ameliaaurum.com/x', '/a b'])
  assert.throws(() => checkCartProduct(bad, 'ameliaaurum.com'), Refused, `refused: ${bad}`);
console.log('PASS: cart allow rules (requestVerdict, checkCartProduct)');

// --- the add button: the real storefront labels (ebda-store apps/web), whole-name match
for (const ok of ['Add to cart', 'Add to bag', 'Add to Cart', 'add to cart', 'إضافة للسلة', 'أضف إلى السلة'])
  assert.ok(ADD_BUTTON_NAME.test(ok), `the add button "${ok}" is found`);
for (const no of ['Add to wishlist', 'Add to compare', 'إضافة للمفضلة', 'إضافة إلى المقارنة', 'أضف الكل إلى السلة', 'Added to cart', 'اتضاف للسلة', 'Pre-order', 'Buy now', 'Checkout', 'ضيف قسم'])
  assert.ok(!ADD_BUTTON_NAME.test(no), `"${no}" is not the add button`);
// --- the cookie banner: only the privacy-preserving choice is ever clicked (Ebda's banner: «رفض الكل» / «قبول» / «تخصيص»)
for (const ok of ['رفض الكل', 'رفض', 'Reject all', 'Decline', 'Essential only', 'necessary only'])
  assert.ok(DECLINE_COOKIES_NAME.test(ok), `"${ok}" is the decline choice`);
for (const no of ['قبول', 'قبول الكل', 'Accept', 'Accept all', 'تخصيص', 'Customise', 'اعرف المزيد', 'إضافة للسلة'])
  assert.ok(!DECLINE_COOKIES_NAME.test(no), `"${no}" is never clicked`);
// --- what the add button reads when it cannot be used
for (const ok of ['غير متوفر', 'نفدت الكمية', 'Out of stock', 'Sold out'])
  assert.ok(UNAVAILABLE_BUTTON_NAME.test(ok), `"${ok}" is the unavailable label`);
assert.ok(!UNAVAILABLE_BUTTON_NAME.test('إضافة للسلة') && !UNAVAILABLE_BUTTON_NAME.test('Add to cart'));
console.log('PASS: cookie decline and unavailable labels');
// --- the add's outcome comes from the RESPONSE, not from the request being let through
assert.equal(isCartAddRequest('POST', `${A}/api/v1/stores/s1/cart/items`), true);
assert.equal(isCartAddRequest('GET', `${A}/api/v1/stores/s1/cart/items`), false);
assert.equal(isCartAddRequest('POST', `${A}/api/v1/stores/s1/cart/sync`), false, 'the sync is not the add');
for (const s of [200, 201, 204]) assert.deepEqual([cartAddVerdict(s).added, cartAddVerdict(s).error], [true, null], `${s} is added`);
for (const s of [400, 409, 429, 422, 500, 302]) {
  const v = cartAddVerdict(s);
  assert.equal(v.added, false, `${s} is not added`);
  assert.equal(v.status, s);
  assert.match(v.error, new RegExp(String(s)));
}
assert.equal(cartAddVerdict(null).added, false, 'no response is not added');
assert.equal(cartAddVerdict(undefined).status, null);
console.log('PASS: add button labels and add outcome (cartAddVerdict)');

// --- the redirect rule: every URL a navigation passes through is checked, not only the one that was typed
assert.deepEqual(offListHosts(['https://ebda.app/']), [], 'a plain allowed page is fine');
assert.deepEqual(offListHosts(['https://shop.myebda.com/', 'https://shop.myebda.com/ar']), [], 'a hop inside the allow-list is fine');
assert.deepEqual(
  offListHosts(['https://ebda.app/', 'https://evil.example/landing']),
  ['evil.example'],
  'a redirect to a fake off-list target is caught'
);
assert.deepEqual(offListHosts(['https://ebda.app/', 'http://ebda.app/']), ['ebda.app'], 'a downgrade to http is off the rule');
assert.deepEqual(offListHosts(['https://ebda.app.evil.com/']), ['ebda.app.evil.com'], 'a look-alike host is caught');
assert.deepEqual(offListHosts(['https://evilebda.app/']), ['evilebda.app'], 'a look-alike suffix is caught');
assert.deepEqual(offListHosts(['about:blank', 'blob:https://ebda.app/x']), [], 'about:blank and blob are not hosts');
assert.deepEqual(offListHosts(['not a url']), [], 'an unparsable string is not a host');
assert.deepEqual(
  offListHosts(['https://evil.example/a', 'https://evil.example/b', 'https://other.example/']),
  ['evil.example', 'other.example'],
  'each off-list host is listed once'
);
assert.equal(hostAllowed('amelia.myebda.com'), true);
assert.equal(hostAllowed('example.com'), false);
console.log('PASS: redirect rule (offListHosts)');

// --- frames: the allow-list binds the MAIN frame; a child frame from another host is reported, never a failure
assert.equal(frameVerdict(true, 'https://ebda.app/').kind, 'ok');
assert.equal(frameVerdict(true, 'https://evil.example/').kind, 'violation', 'the main frame off the list fails the run');
assert.deepEqual(frameVerdict(true, 'https://evil.example/').hosts, ['evil.example']);
assert.equal(frameVerdict(false, 'https://www.google.com/maps/embed?x=1').kind, 'third-party', 'a map iframe is reported, not refused');
assert.deepEqual(frameVerdict(false, 'https://www.google.com/maps/embed?x=1').hosts, ['www.google.com']);
assert.equal(frameVerdict(false, 'https://shop.myebda.com/widget').kind, 'ok', 'a child frame on the list is nothing to report');
assert.equal(frameVerdict(false, 'about:blank').kind, 'ok', 'about:blank is not a host');
console.log('PASS: frame rule (main frame binds the allow-list, child frames are third-party)');

// --- the overflow self-check: a page wider than the width MUST report overflow (mobile zoom-out used to hide it)
if (process.env.QA_VIEWPORT_BROWSER === '1') {
  const wide = await measureFixture('<!doctype html><meta name="viewport" content="width=device-width"><body style="margin:0"><div id="wide" style="width:600px;height:50px;background:#ccc">wide</div></body>', 390);
  assert.equal(wide.overflow, true, `a 600 px page at 390 must report overflow (scrollWidth ${wide.scrollWidth}, layout ${wide.layoutWidth})`);
  assert.ok(wide.scrollWidth >= 600, 'scrollWidth is the page width, not a zoomed-out number');
  assert.equal(wide.layoutWidth, 390);
  assert.ok(wide.offenders.some(o => o.el.startsWith('div#wide')), 'the wide element is named');
  const fits = await measureFixture('<!doctype html><meta name="viewport" content="width=device-width"><body style="margin:0"><div style="width:300px;height:50px">fits</div><button style="width:30px;height:30px">x</button></body>', 390);
  assert.equal(fits.overflow, false, 'a page that fits reports no overflow');
  assert.equal(fits.tapTargets.underMin, 1, 'the 30 px button is a small tap target');
  const scroller = await measureFixture('<!doctype html><body style="margin:0"><div style="width:390px;overflow-x:auto"><div style="width:900px;height:20px">strip</div></div></body>', 390);
  assert.equal(scroller.overflow, false, 'a wide strip inside its own scroller is not page overflow');
  // sr-only elements are not tap targets; a pseudo-element that extends the hit area counts (raw and effective both reported)
  const fx = await measureFixture(
    `<!doctype html><meta name="viewport" content="width=device-width"><body style="margin:0;padding:20px">
     <a href="#a" style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0,0,0,0);white-space:nowrap">skip to content</a>
     <a href="#b" style="display:inline-block;width:1px;height:1px;margin:0">tiny</a>
     <style>.stretch{position:relative;display:inline-block;width:20px;height:20px}.stretch::after{content:"";position:absolute;top:-14px;left:-14px;width:48px;height:48px}
     .nopseudo{display:inline-block;width:20px;height:20px}</style>
     <div style="margin-top:60px"><a class="stretch" href="#c">c</a> <a class="nopseudo" href="#d">d</a></div></body>`,
    390
  );
  assert.equal(fx.tapTargets.ignoredSrOnly, 2, 'the clipped skip link and the 1x1 link are ignored');
  assert.equal(fx.tapTargets.checked, 2, 'only the two real links are counted');
  assert.equal(fx.tapTargets.underMinRaw, 2, 'raw: both 20 px links are small');
  assert.equal(fx.tapTargets.underMin, 1, 'effective: the 48 px ::after rescues the stretched link, the plain one stays small');
  assert.ok(fx.tapTargets.items[0].el.includes('nopseudo'), 'the plain link is the one reported');
  assert.equal(fx.tapTargets.items[0].effectiveWidth, 20);
  // the cookie banner is declined (never accepted or customised); no banner is 'none'
  const banner = (extra = '') => `<!doctype html><meta name="viewport" content="width=device-width"><body style="margin:0">
    <main><p>page</p><button id="add" style="margin-top:700px">إضافة للسلة</button></main>
    <div role="dialog" aria-label="إعدادات ملفات الارتباط" id="ck" style="position:fixed;bottom:0;left:0;right:0;background:#fff;padding:12px">
      <button id="accept" onclick="window.__c='accept';document.getElementById('ck').remove()">قبول</button>
      <button id="decline" onclick="window.__c='decline';document.getElementById('ck').remove()">رفض الكل</button>
      <button id="custom" onclick="window.__c='custom'">تخصيص</button>${extra}</div></body>`;
  await withFixturePage(banner(), 390, async page => {
    assert.equal(await dismissCookieBanner(page), 'declined');
    assert.equal(await page.evaluate(() => window.__c), 'decline', 'only the decline button was clicked');
    assert.equal(await dismissCookieBanner(page), 'none', 'no banner left: nothing to do');
  });
  await withFixturePage('<!doctype html><body><button>إضافة للسلة</button></body>', 390, async page => {
    assert.equal(await dismissCookieBanner(page), 'none', 'a page with no banner');
  });
  // a banner with only accept / customise is left alone
  await withFixturePage('<!doctype html><body><div role="dialog"><button onclick="window.__c=1">قبول</button><button onclick="window.__c=2">تخصيص</button></div></body>', 390, async page => {
    assert.equal(await dismissCookieBanner(page), 'none');
    assert.equal(await page.evaluate(() => window.__c), undefined, 'nothing was clicked');
  });
  // a required option: the first IN-STOCK choice is picked, a disabled one never; the wishlist toggle is not an option
  await withFixturePage(
    `<!doctype html><body><button aria-pressed="false" aria-label="إضافة للمفضلة">♡</button>
     <div role="radiogroup"><button role="radio" aria-checked="false" disabled>صغير</button><button role="radio" aria-checked="false" id="b" onclick="window.__o='b'">كبير</button></div></body>`,
    390,
    async page => {
      assert.equal(await pickFirstInStockOption(page), true);
      assert.equal(await page.evaluate(() => window.__o), 'b', 'the in-stock option was chosen');
    }
  );
  await withFixturePage('<!doctype html><body><select><option value="">اختر</option><option value="s" disabled>S</option><option value="m">M</option></select></body>', 390, async page => {
    assert.equal(await pickFirstInStockOption(page), true);
    assert.equal(await page.evaluate(() => document.querySelector('select').value), 'm', 'the first enabled option');
  });
  await withFixturePage('<!doctype html><body><div role="radiogroup"><button role="radio" aria-checked="false" disabled>صغير</button><button role="radio" aria-checked="false" disabled>كبير</button></div></body>', 390, async page => {
    assert.equal(await pickFirstInStockOption(page), false, 'every option out of stock: nothing to pick');
  });
  console.log('PASS: cookie decline and option pick on fixtures');
  console.log('PASS: tap-target self-check (sr-only ignored, pseudo-element hit area counted)');
  console.log('PASS: overflow self-check (wide fixture reports overflow, fitting and scroller fixtures do not)');
} else {
  console.log('SKIP: overflow self-check (set QA_VIEWPORT_BROWSER=1 with Chromium)');
}
