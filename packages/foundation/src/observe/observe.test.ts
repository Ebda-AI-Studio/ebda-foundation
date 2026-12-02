import { describe, expect, it, vi } from 'vitest';
import { readFileSync } from 'node:fs';
import { redactSensitiveQuery, DENIED_KEY, buildAlertText, errClass, maskEmail, maskPhone, maskPhones, memoryThrottle, redactEmails, redactFreeText, safeMessage, scrubEvent, scrubRequestUrl, telegramAlert, type EventLike } from './index';

type V = { maskPhones: [string, string][]; redactEmails: [string, string][]; scrubRequestUrl: [string, string | null][]; safeMessage: [string, string][] };
const v = JSON.parse(readFileSync(new URL('../../../../vectors/redaction.json', import.meta.url), 'utf8')) as V;

describe('redaction vectors', () => {
  it('maskPhones', () => { for (const [i, o] of v.maskPhones) expect(maskPhones(i), JSON.stringify(i)).toBe(o); });
  it('redactEmails', () => { for (const [i, o] of v.redactEmails) expect(redactEmails(i), JSON.stringify(i)).toBe(o); });
  it('scrubRequestUrl', () => { for (const [i, o] of v.scrubRequestUrl) expect(scrubRequestUrl(i) ?? null, i).toBe(o); });
  it('safeMessage', () => { for (const [i, o] of v.safeMessage) expect(safeMessage(new Error(i)), i).toBe(o); });
});

describe('masks', () => {
  it('ids are not phones: a UUID or a 16+ hex id survives maskPhones, redactFreeText and safeMessage; the phone beside it still masks (2026-12-02: real P1 alerts lost the store id)', () => {
    const amelia = '1bb14d0e-0cb8-4cb4-b939-e889c4bc2ebc';
    const digitHeavy = '20261201-9988-4777-8666-0123456789ab'; // hyphen-separated digit runs: 8+ digits in a row, a phone shape
    const allDigits = '12345678-1234-4123-8123-123456789012';
    const line = `POSTGRES_REMOVED http DELETE /api/v1/stores/${amelia}/product-models/${digitHeavy} order ${allDigits} call +20 101 234 5678 or 01012345678`;
    const want = `POSTGRES_REMOVED http DELETE /api/v1/stores/${amelia}/product-models/${digitHeavy} order ${allDigits} call [phone] or [phone]`;
    expect(maskPhones(line)).toBe(want);
    expect(redactFreeText(line)).toBe(want);
    expect(safeMessage(new Error(line), 400)).toBe(want);
    expect(maskPhones('trace 0a1b2c3d4e5f60718293a4b5c6d7e8f9')).toBe('trace 0a1b2c3d4e5f60718293a4b5c6d7e8f9');
    // not protected: a pure-digit run (a phone or a card), and an id with a letter glued to it
    expect(maskPhones('card 1234567890123456')).toBe('card [phone]');
    expect(maskPhones('+201012345678')).toBe('[phone]');
  });
  it('maskPhones keeps undefined and passes through the empty string', () => {
    expect(maskPhones(undefined)).toBeUndefined();
    expect(maskPhones('')).toBe('');
  });
  it('single-value masks (Store)', () => {
    expect(maskPhone('+201012345678')).toBe('+201 ****5678');
    expect(maskPhone('٠١٠١٢٣٤٥٦٧٨')).toBe('****5678'); // Arabic-Indic digits are stripped by \D in the Store mask; documented in the PR body
    expect(maskEmail('ahmad@gmail.com')).toBe('a***@gmail.com');
  });
  it('redactFreeText now hides Arabic-Indic phones too but still spares ISO dates and order refs', () => {
    expect(redactFreeText('كلمني على ٠١٠١٢٣٤٥٦٧٨ بعد العصر')).toBe('كلمني على [phone] بعد العصر');
    expect(redactFreeText('موعد 2026-09-30 طلب ORD-20260930-001')).toBe('موعد 2026-09-30 طلب ORD-20260930-001');
    expect(redactFreeText('call 9999 8888')).toBe('call [phone]');
  });
  it('safeMessage is bounded and errClass never echoes text', () => {
    expect(safeMessage('x'.repeat(500)).length).toBe(200);
    expect(errClass(Object.assign(new RangeError('01012345678'), { code: 'E_BAD' }))).toBe('RangeError:E_BAD');
    expect(errClass('01012345678')).toBe('string');
    expect(errClass(null)).toBe('null');
  });
});

describe('scrubEvent (strictest of Store + Chat)', () => {
  const event = (): EventLike => ({
    message: 'تعذر الإرسال إلى منى علي 01012345678',
    transaction: 'GET /contacts/201012345678',
    user: { id: '1', username: 'منى علي' },
    extra: { name: 'محمد أحمد' },
    tags: { phone: '01012345678' },
    contexts: { x: 1 },
    spans: [{ description: 'SELECT * FROM t WHERE phone=01012345678' }],
    request: {
      url: 'https://chat.ebda.app/api/contacts/%D9%A0%D9%A1%D9%A0%D9%A1%D9%A2%D9%A3%D9%A4%D9%A5%D9%A6%D9%A7%D9%A8/x?q=01012345678',
      data: { body: 'مرحبا' }, cookies: 'a=b', query_string: 'q=01012345678',
      headers: { 'User-Agent': 'x', Authorization: 'Bearer s', Cookie: 'c', 'x-ebda-client-ip': '1.2.3.4', 'CF-Ray': 'r' },
    },
    exception: { values: [{ type: 'Error', value: 'bad number 01112223334 for mona@example.com' }] },
    breadcrumbs: [{ message: 'sent to +201112223334', data: { to: '01112223334' }, category: 'x' }],
  });
  it('drops every identity-bearing field and masks what stays', () => {
    const out = scrubEvent(event());
    expect(out.user).toBeUndefined(); expect(out.extra).toBeUndefined(); expect(out.tags).toBeUndefined(); expect(out.contexts).toBeUndefined(); expect(out.spans).toBeUndefined();
    expect(out.request).toEqual({ url: 'https://chat.ebda.app/api/contacts/[phone]/x', headers: { 'User-Agent': 'x', 'CF-Ray': 'r' } });
    expect(out.message).toBe('تعذر الإرسال إلى منى علي [phone]');
    expect(out.transaction).toBe('GET /contacts/[phone]');
    expect(out.exception?.values?.[0]?.value).toBe('bad number [phone] for [email]');
    expect(out.breadcrumbs).toEqual([{ category: 'x', message: 'sent to [phone]' }]);
  });
  it('does not mutate a frozen event and leaves no 8+ digit run in the output', () => {
    const e = Object.freeze(event());
    const out = scrubEvent(e);
    expect(out).not.toBe(e);
    expect(e.user).toBeDefined();
    expect(JSON.stringify(out)).not.toMatch(/\d{8,}/);
  });
  it('an unparseable url is removed, not kept raw', () => {
    expect(scrubEvent({ request: { url: 'not a url' } }).request?.url).toBeUndefined();
  });
});

describe('telegramAlert', () => {
  const base = { product: 'Ebda Chat', level: 'p0' as const, title: 'instapay_confirmed_not_granted' };
  it('builds the shared header: product first, level + scope, env, masked body/fields, denied keys dropped', () => {
    const t = buildAlertText({
      ...base, scope: 'workspace', scopeLine: 'abcd1234…', env: 'production', runbook: 'https://docs/x.md',
      fields: { orderId: 'o_1', customerName: 'محمد أحمد', phone: '01012345678', note: 'اتصل 01012345678', ids: ['a', 'b'], deep: { a: 1 } },
      body: 'العميل منى على 01112223334', context: { name: 'منى', ref: 'r1', note: 'x@y.com', apiKey: 'k-123', nested: { authToken: 't' } },
    });
    expect(t.split('\n').slice(0, 4)).toEqual(['🔴 Ebda Chat: instapay_confirmed_not_granted', '[P0 WORKSPACE]', 'workspace=abcd1234…', 'env=production · runbook=https://docs/x.md']);
    expect(t).toContain('orderId=o_1'); expect(t).toContain('ids=a,b'); expect(t).toContain('note=اتصل [phone]');
    expect(t).not.toContain('محمد'); expect(t).toContain('"name": "منى"'); // context keeps product-authored keys (an error name, a store name) expect(t).not.toMatch(/\d{8,}/); expect(t).not.toContain('x@y.com');
    expect(t).toContain('العميل منى على [phone]'); // free-text Arabic names cannot be detected: only structured denied keys drop them (PR body: residual)
    expect(t).not.toContain('deep'); expect(t).not.toContain('k-123'); expect(t).toContain('"ref": "r1"');
  });
  it('a long body keeps its 3500 chars and an ellipsis; a digits-only id prefix in the scope line stays readable', () => {
    const t = buildAlertText({ ...base, scope: 'store', scopeLine: 'Demo Shop (demo-shop · 00000000…)', body: 'X'.repeat(8000) });
    expect(t).toContain('store=Demo Shop (demo-shop · 00000000…)');
    expect(t.endsWith('…')).toBe(true);
    expect(t.length).toBeGreaterThan(3500);
    expect(t.length).toBeLessThanOrEqual(4096);
  });
  it('platform scope has no scope line; info is blue; text is capped at 4096', () => {
    expect(buildAlertText({ ...base, level: 'info', scopeLine: 'ignored' }).split('\n').slice(0, 2)).toEqual(['🔵 Ebda Chat: instapay_confirmed_not_granted', '[INFO PLATFORM]']);
    expect(buildAlertText({ ...base, context: { big: 'z'.repeat(9000) } }).length).toBeLessThanOrEqual(4096);
  });
  it('skips without a token or chat, sends once, and never throws', async () => {
    const fetchOk = vi.fn(async () => new Response('{}', { status: 200 }));
    expect(await telegramAlert({ fetch: fetchOk }, base)).toBe('skipped');
    expect(fetchOk).not.toHaveBeenCalled();
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: fetchOk }, base)).toBe('sent');
    const [url, init] = fetchOk.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe('https://api.telegram.org/bott/sendMessage');
    expect(JSON.parse(String(init.body))).toMatchObject({ chat_id: 'c' });
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: vi.fn(async () => new Response('no', { status: 500 })) }, base)).toBe('failed');
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: vi.fn(async () => { throw new Error('boom 01012345678'); }) }, base)).toBe('failed');
  });
  it('reports a rejection and a throw to onError, sends disable_web_page_preview when asked, and survives a throwing onError', async () => {
    const seen: unknown[] = [];
    const onError = (i: unknown) => { seen.push(i); };
    const bad = vi.fn(async () => new Response('chat not found', { status: 400 }));
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: bad as unknown as typeof fetch, onError, disableWebPagePreview: true }, base)).toBe('failed');
    expect(JSON.parse(String((bad.mock.calls[0] as unknown as [string, RequestInit])[1].body))).toMatchObject({ disable_web_page_preview: true });
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: vi.fn(async () => { throw new Error('x'); }) as unknown as typeof fetch, onError }, base)).toBe('failed');
    expect(seen).toEqual([{ status: 400, detail: 'chat not found' }, { err: expect.any(Error) }]);
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: bad as unknown as typeof fetch, onError: () => { throw new Error('logger down'); } }, base)).toBe('failed');
    const plain = vi.fn(async () => new Response('{}'));
    await telegramAlert({ token: 't', chatId: 'c', fetch: plain as unknown as typeof fetch }, base);
    expect(JSON.parse(String((plain.mock.calls[0] as unknown as [string, RequestInit])[1].body))).not.toHaveProperty('disable_web_page_preview');
  });
  it('times out a fetch that never settles', async () => {
    const hang = vi.fn((_u: string, init?: RequestInit) => new Promise<Response>((_r, rej) => init?.signal?.addEventListener('abort', () => rej(new Error('aborted')))));
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: hang as unknown as typeof fetch, timeoutMs: 20 }, base)).toBe('failed');
  });
  it('throttles identical alerts and states how many it swallowed', async () => {
    let now = 0;
    const throttle = memoryThrottle(() => now);
    const bodies: string[] = [];
    const f = vi.fn(async (_u: string, init?: RequestInit) => { bodies.push(JSON.parse(String(init?.body)).text); return new Response('{}'); });
    const cfg = { token: 't', chatId: 'c', fetch: f as unknown as typeof fetch };
    expect(await telegramAlert(cfg, base, { throttle })).toBe('sent');
    expect(await telegramAlert(cfg, base, { throttle })).toBe('throttled');
    expect(await telegramAlert(cfg, base, { throttle })).toBe('throttled');
    expect(await telegramAlert(cfg, { ...base, title: 'other' }, { throttle })).toBe('sent');
    now = 10 * 60_000 + 1;
    expect(await telegramAlert(cfg, base, { throttle })).toBe('sent');
    expect(bodies.at(-1)).toContain('(suppressed 2 more since the last alert)');
  });
  it('a throttle store that throws still never throws out of telegramAlert', async () => {
    const throttle = { claim: () => { throw new Error('redis down'); } };
    expect(await telegramAlert({ token: 't', chatId: 'c', fetch: vi.fn() as unknown as typeof fetch }, base, { throttle })).toBe('failed');
  });
  it('DENIED_KEY covers the keys that carry people and credentials', () => {
    for (const k of ['name', 'customerName', 'phone', 'waId', 'wa_id', 'botToken', 'password', 'authorization', 'email', 'body']) expect(DENIED_KEY.test(k), k).toBe(true);
    for (const k of ['orderId', 'workspace', 'error', 'count']) expect(DENIED_KEY.test(k), k).toBe(false);
  });
});

describe('linear time on adversarial input (CodeQL js/polynomial-redos)', () => {
  const ms = (f: () => unknown) => {
    const t = performance.now();
    f();
    return performance.now() - t;
  };
  it('url-scrub: 10k "[", 10k spaces, repeated separators and a long unterminated key stay under 50 ms', () => {
    const inputs = ['['.repeat(10_000), ' '.repeat(10_000), '?'.repeat(10_000), '&'.repeat(10_000), '/'.repeat(10_000), 'a'.repeat(10_000), 'a=['.repeat(3_000), '?q[[[[' + '['.repeat(10_000), '?' + '['.repeat(10_000) + '=x', '[]'.repeat(5_000)];
    for (const i of inputs) {
      expect(ms(() => redactSensitiveQuery(i)), i.slice(0, 8)).toBeLessThan(50);
      expect(ms(() => redactSensitiveQuery(`?${i}=1&q=${i}`)), i.slice(0, 8)).toBeLessThan(50);
    }
  });
  it('array-suffix keys are still recognised exactly as before', () => {
    for (const k of ['q[]', 'q[0]', 'Q[1]', 'search[x]']) expect(redactSensitiveQuery(`?${k}=secret`), k).toContain('[Filtered]');
    for (const k of ['q[a]b]', 'q[0]x', 'page[]', 'qq']) expect(redactSensitiveQuery(`?${k}=secret`), k).not.toContain('[Filtered]');
    expect(redactSensitiveQuery('?q[[0]=secret')).toContain('[Filtered]'); // leftmost "[" after the last "]": the old regex stripped from the first "["
  });
  it('scrubEvent and the masks stay linear on 10k spaces, digits and "[" too', () => {
    const big = ' '.repeat(10_000);
    expect(ms(() => scrubEvent({ message: big + 'x' + big, request: { url: 'https://x.ebda.app/' + '['.repeat(10_000) } }))).toBeLessThan(50);
    expect(ms(() => maskPhones('0'.repeat(10_000)))).toBeLessThan(50);
    expect(ms(() => redactEmails('@'.repeat(5_000) + ' ' + 'a'.repeat(5_000)))).toBeLessThan(50);
  });
});
