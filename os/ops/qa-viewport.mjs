#!/usr/bin/env node
// qa-viewport - ONE reviewed phone-width check (PHONE-WIDTH-TOOL-1216). Opens a page in headless Chromium at a phone width and writes
// a full-page PNG plus a JSON report: horizontal overflow (with the elements that cause it), tap targets under 44 px, console errors.
//
//   qa-viewport.mjs --url <https url> --out <dir> [--width 390] [--lang ar|en] [--state <storageState.json>] [--check-only]
//
//   --url    https only, host on the allow-list: ebda.app, *.ebda.app, myebda.com, *.myebda.com, ameliaaurum.com, www.ameliaaurum.com
//   --out    a directory under a session scratchpad (/private/tmp/claude-501/**/scratchpad/**)
//   --state  optional Playwright storageState json under ~/.claude/qa-state/ (a saved login of a throwaway account)
//   --width  200..1600 (default 390)      --lang  ar | en (default en): browser locale + Accept-Language
//   --check-only  validate the arguments, print the resolved plan as JSON, open nothing (used by the tests and in CI)
//
//   --cart-product <path>  QA store only (ameliaaurum.com, www.ameliaaurum.com, ameliaaurum.myebda.com): after the main measure, open that
//          product page, click its own add-to-cart button ONCE (the only non-GET allowed: POST/PUT/PATCH to the store's cart items/sync
//          endpoint, at most 3, only during that click), then open /cart and /checkout and measure them. Never places an order.
//
// READ-ONLY by construction: the page is only navigated and measured. It never types or submits; every request that is not
// GET/HEAD/OPTIONS is aborted (the one cart exception above, and a checkout/order/payment path is blocked even then), and a
// main-frame navigation to a host off the allow-list is aborted. Tap targets skip sr-only elements and count the ::before/::after
// extension of a hit area (reported raw and effective).
// Exit codes: 0 report written (findings are in the report, not the exit code) | 2 refused arguments | 3 browser / navigation failure.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const EXACT_HOSTS = ['ebda.app', 'myebda.com', 'ameliaaurum.com', 'www.ameliaaurum.com'];
const SUFFIX_HOSTS = ['.ebda.app', '.myebda.com'];
const LANGS = { ar: { locale: 'ar-EG', accept: 'ar-EG,ar;q=0.9,en;q=0.5' }, en: { locale: 'en-US', accept: 'en-US,en;q=0.9' } };
const MIN_TAP = 44;
const READ_ONLY_METHODS = new Set(['GET', 'HEAD', 'OPTIONS']);

export class Refused extends Error {}

// --- the cart run (qa-viewport v2): ONLY the QA store may add one product to a cart. Everything else stays read-only.
export const CART_HOSTS = ['ameliaaurum.com', 'www.ameliaaurum.com', 'ameliaaurum.myebda.com'];
/** The only non-GET requests the page's own add-to-cart click may make: the store's cart endpoints (add one item, sync the cart). */
const CART_WRITE_PATH = /(^|\/)cart\/(items|sync)\/?$/i;
/** Anything that looks like placing an order or paying is blocked first, whatever else matches. */
const NEVER_PATH = /checkout|order|pay(ment|ments|ment-intent)?(\/|$|-|_)|place|submit|confirm|charge|intent|session|complete|webhook/i;
const CART_WRITE_METHODS = new Set(['POST', 'PUT', 'PATCH']);
export const MAX_CART_WRITES = 3;

export function cartHostAllowed(host) {
  return CART_HOSTS.includes(String(host || '').toLowerCase());
}

/**
 * The add-to-cart button's accessible name, as the storefront labels it (ebda-store apps/web ProductDetailClient and the commerce
 * components: t('Add to cart', 'إضافة للسلة'), t('Add to bag', 'إضافة للسلة'), t('Add to Cart', 'أضف إلى السلة')). The whole name must match, so
 * "Add to wishlist", "Add to compare" and "أضف الكل إلى السلة" (add all) are not it. There is no stable data-testid on that button.
 */
export const ADD_BUTTON_NAME = /^\s*(add to (cart|bag)|إضافة للسلة|اضافة للسلة|أضف إلى السلة|اضف الى السلة)\s*$/i;

/**
 * The cookie banner's privacy-preserving choice: "decline all / essential only" (Ebda's banner reads «رفض الكل» / "Reject all"). Whole name
 * only, so "قبول" / "Accept" and "تخصيص" / "Customise" are never clicked. Only buttons inside a dialog or a cookie / consent region are looked at.
 */
export const DECLINE_COOKIES_NAME = /^\s*(رفض الكل|رفض|رفض الجميع|الضروري فقط|الأساسية فقط|ملفات أساسية فقط|reject all|reject|decline all|decline|essential only|necessary only|only essential|only necessary)\s*$/i;
const COOKIE_REGION = '[role=dialog], [aria-modal=true], [class*=cookie i], [id*=cookie i], [class*=consent i], [id*=consent i], [aria-label*=cookie i], [aria-label*="ملفات"]';

/** What the product's add button reads when it cannot be used: out of stock / unavailable (it is disabled). */
export const UNAVAILABLE_BUTTON_NAME = /^\s*(غير متوفر|نفدت الكمية|نفد المخزون|out of stock|sold out|unavailable)\s*$/i;

/** The request whose response says whether the add worked: POST/PUT/PATCH to .../cart/items. */
export function isCartAddRequest(method, rawUrl) {
  if (!CART_WRITE_METHODS.has(String(method).toUpperCase())) return false;
  try {
    return /(^|\/)cart\/items\/?$/i.test(new URL(String(rawUrl)).pathname);
  } catch {
    return false;
  }
}

/** What the add's response means: 2xx = added; any other status, or no response (null), = not added, with why. Pure. */
export function cartAddVerdict(status) {
  if (typeof status !== 'number') return { added: false, status: null, error: 'no response from the cart request (timed out or failed); the add button may need an option first' };
  if (status >= 200 && status < 300) return { added: true, status, error: null };
  return { added: false, status, error: `the cart request answered ${status}${[400, 409, 429].includes(status) ? ' (refused: invalid, conflict or rate-limited)' : ''}` };
}

/**
 * A product path on the store, as `/products/x`, `/ar/products/x` or `/en/products/x`: an optional /ar or /en prefix, then segments of
 * Unicode letters, digits, marks and `. _ ~ -` (an Arabic slug is fine, a segment that is already percent-encoded is fine). No query or
 * fragment, no `..` (also not hidden as %2e%2e), no encoded slash, no scheme or `//`. Returns the path with every segment percent-encoded,
 * which is what the browser is sent to.
 */
export function checkCartProduct(raw, host) {
  if (!cartHostAllowed(host)) throw new Refused(`--cart-product is only allowed on the QA store (${CART_HOSTS.join(', ')}), not ${host}`);
  const p = String(raw);
  const bad = () => new Refused(`--cart-product must be a plain product path like /products/x or /ar/products/x (got ${raw})`);
  if (p.length < 2 || p.length > 200 || !p.startsWith('/') || p.includes('//')) throw bad();
  const segments = p.slice(1).split('/');
  if (segments[0] === 'ar' || segments[0] === 'en') segments.shift();
  if (segments.length === 0) throw bad();
  const out = [];
  for (const seg of segments) {
    if (!/^[\p{L}\p{N}\p{M}._~%-]+$/u.test(seg)) throw bad(); // no ? # \ space or control character
    let decoded;
    try {
      decoded = decodeURIComponent(seg);
    } catch {
      throw bad();
    }
    if (decoded === '.' || decoded === '..' || decoded.includes('/') || decoded.includes('\\') || /[\p{Cc}?#]/u.test(decoded)) throw bad();
    out.push(encodeURIComponent(decoded));
  }
  const prefix = p.slice(1).split('/')[0];
  return '/' + (prefix === 'ar' || prefix === 'en' ? prefix + '/' : '') + out.join('/');
}

/**
 * The one rule for every request of a run: 'allow' | 'block' with a reason. Pure, so the allow rules are tested without a browser.
 * gate = { cart: boolean (cart run on the QA store), phase: 'idle' | 'add' (only while the add button is being clicked), writesLeft }.
 * A non-GET is allowed only in the add phase, only POST/PUT/PATCH to the store's own cart endpoint on an allow-listed host, a few times
 * at most. A checkout or order-looking path is blocked before any other rule, in every phase.
 */
export function requestVerdict(method, rawUrl, gate = {}) {
  const m = String(method || 'GET').toUpperCase();
  if (READ_ONLY_METHODS.has(m)) return { verdict: 'allow', reason: 'read-only' };
  let u;
  try {
    u = new URL(String(rawUrl));
  } catch {
    return { verdict: 'block', reason: 'unparsable url' };
  }
  if (NEVER_PATH.test(u.pathname)) return { verdict: 'block', reason: 'checkout/order/payment path is never allowed' };
  if (!gate.cart) return { verdict: 'block', reason: 'not a cart run: read-only' };
  if (gate.phase !== 'add') return { verdict: 'block', reason: 'outside the add-to-cart click' };
  if (!CART_WRITE_METHODS.has(m)) return { verdict: 'block', reason: `method ${m} is not a cart write` };
  if (u.protocol !== 'https:' || !hostAllowed(u.hostname)) return { verdict: 'block', reason: 'host is off the allow-list' };
  if (!CART_WRITE_PATH.test(u.pathname)) return { verdict: 'block', reason: 'not the cart items/sync endpoint' };
  if (!(gate.writesLeft > 0)) return { verdict: 'block', reason: 'cart write limit reached' };
  return { verdict: 'allow', reason: 'cart write during the add click' };
}

export function hostAllowed(host) {
  const h = String(host || '').toLowerCase();
  return EXACT_HOSTS.includes(h) || SUFFIX_HOSTS.some(s => h.length > s.length && h.endsWith(s));
}

/** The URL, or a Refused: https, an allow-listed host, no credentials, no port. */
export function checkUrl(raw) {
  let u;
  try {
    u = new URL(String(raw));
  } catch {
    throw new Refused(`--url is not a URL: ${raw}`);
  }
  if (u.protocol !== 'https:') throw new Refused(`--url must be https (got ${u.protocol})`);
  if (u.username || u.password) throw new Refused('--url must not carry credentials');
  if (u.port) throw new Refused('--url must not set a port');
  if (!hostAllowed(u.hostname)) throw new Refused(`host not on the allow-list: ${u.hostname}`);
  return u;
}

const real = p => {
  // the deepest existing ancestor is resolved, so a symlink or `..` cannot step out of a root
  let dir = path.resolve(p);
  const tail = [];
  while (!fs.existsSync(dir)) {
    tail.unshift(path.basename(dir));
    const up = path.dirname(dir);
    if (up === dir) break;
    dir = up;
  }
  return path.join(fs.realpathSync(dir), ...tail);
};
const under = (p, root) => p === root || p.startsWith(root.endsWith(path.sep) ? root : root + path.sep);

/** Roots an --out dir may live in: a session scratchpad (env QA_VIEWPORT_OUT_ROOTS adds roots for tests). */
export function outRoots(env = process.env) {
  return (env.QA_VIEWPORT_OUT_ROOTS || '').split(':').filter(Boolean).map(real);
}
export function checkOut(raw, env = process.env) {
  if (!raw) throw new Refused('--out is required');
  const p = real(raw);
  const scratch = p.startsWith('/private/tmp/claude-501/') && p.split(path.sep).includes('scratchpad');
  if (!scratch && !outRoots(env).some(r => under(p, r))) throw new Refused(`--out must be under a session scratchpad: ${raw}`);
  return p;
}
export function checkState(raw, env = process.env) {
  if (raw === undefined) return null;
  const root = real(env.QA_VIEWPORT_STATE_ROOT || path.join(os.homedir(), '.claude', 'qa-state'));
  const p = real(raw);
  if (!under(p, root) || p === root) throw new Refused(`--state must be a file under ${root}`);
  if (!fs.existsSync(p) || !fs.statSync(p).isFile()) throw new Refused(`--state file not found: ${raw}`);
  return p;
}

const KNOWN = new Set(['url', 'width', 'lang', 'state', 'out', 'check-only', 'cart-product']);
export function parseArgs(argv, env = process.env) {
  const o = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (!a.startsWith('--')) throw new Refused(`unexpected argument: ${a}`);
    const k = a.slice(2);
    if (!KNOWN.has(k)) throw new Refused(`unknown option: ${a}`);
    if (k === 'check-only') {
      o[k] = true;
      continue;
    }
    const v = argv[++i];
    if (v === undefined || v.startsWith('--')) throw new Refused(`${a} needs a value`);
    if (k in o) throw new Refused(`${a} given twice`);
    o[k] = v;
  }
  if (!o.url) throw new Refused('--url is required');
  const url = checkUrl(o.url);
  const width = o.width === undefined ? 390 : Number(o.width);
  if (!Number.isInteger(width) || width < 200 || width > 1600) throw new Refused('--width must be a whole number from 200 to 1600');
  const lang = o.lang ?? 'en';
  if (!(lang in LANGS)) throw new Refused('--lang must be ar or en');
  const cartProduct = o['cart-product'] === undefined ? null : checkCartProduct(o['cart-product'], url.hostname);
  return { url: url.href, host: url.hostname, width, lang, state: checkState(o.state, env), out: checkOut(o.out, env), checkOnly: Boolean(o['check-only']), cartProduct };
}

/**
 * Offending hosts among the URLs a navigation passed through (the redirect hops, the final page, every frame): a main-frame URL
 * off the allow-list. Pure, so the redirect rule is testable without a browser. `about:blank` is not a host.
 */
export function offListHosts(urls) {
  const bad = [];
  for (const raw of urls) {
    let u;
    try {
      u = new URL(String(raw));
    } catch {
      continue;
    }
    if (u.protocol === 'about:' || u.protocol === 'blob:' || u.protocol === 'data:') continue;
    if (u.protocol !== 'https:' || !hostAllowed(u.hostname)) bad.push(u.host || u.protocol);
  }
  return [...new Set(bad)];
}

/**
 * What a frame's URL means for the allow-list: the MAIN frame (and its redirect chain) must stay on the list, so an off-list URL
 * there is a `violation`; a CHILD frame (a map, a payment widget) may load from anywhere and is only `third-party`, reported in the
 * JSON and never a failure. Pure, so both halves are testable without a browser.
 */
export function frameVerdict(isMain, url) {
  const hosts = offListHosts([url]);
  if (hosts.length === 0) return { kind: 'ok', hosts };
  return { kind: isMain ? 'violation' : 'third-party', hosts };
}

/**
 * Runs inside the page: measures overflow, small tap targets. No clicks, no input. `width` is the layout viewport the run asked
 * for (--width): overflow is `scrollWidth > width`, never judged against a zoomed-out `innerWidth`.
 */
export function measurePage({ minTap, width }) {
  const vw = width || window.innerWidth;
  const doc = document.documentElement;
  const shown = el => {
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden' || Number(cs.opacity) === 0) return false;
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  };
  const clipped = el => {
    for (let p = el.parentElement; p && p !== document.body; p = p.parentElement) {
      const ox = getComputedStyle(p).overflowX;
      if (ox === 'hidden' || ox === 'auto' || ox === 'scroll' || ox === 'clip') {
        const pr = p.getBoundingClientRect();
        if (pr.right <= vw + 1 && pr.left >= -1) return true; // an own scroller that itself fits the screen
      }
    }
    return false;
  };
  const label = el => {
    const cls = typeof el.className === 'string' ? el.className.trim().split(/\s+/).slice(0, 4).join('.') : '';
    const text = (el.getAttribute('aria-label') || el.textContent || '').trim().replace(/\s+/g, ' ').slice(0, 40);
    return `${el.tagName.toLowerCase()}${el.id ? '#' + el.id : ''}${cls ? '.' + cls : ''}${text ? ` "${text}"` : ''}`;
  };
  const offenders = [];
  for (const el of document.body.querySelectorAll('*')) {
    if (offenders.length >= 25) break;
    if (!shown(el)) continue;
    const r = el.getBoundingClientRect();
    if ((r.right > vw + 1 || r.left < -1) && !clipped(el))
      offenders.push({ el: label(el), left: Math.round(r.left), right: Math.round(r.right), width: Math.round(r.width) });
  }
  const sel = 'a[href],button,input:not([type=hidden]),select,textarea,summary,[role=button],[role=link],[role=tab],[role=switch],[role=checkbox],[role=menuitem],[role=option]';
  // Visually hidden text (sr-only / visually-hidden: 1x1 and clipped) is not a tap target a finger can hit: not counted.
  const srOnly = el => {
    const cs = getComputedStyle(el);
    const r = el.getBoundingClientRect();
    const clipRect = /^rect\(\s*0(px)?[ ,]+0(px)?[ ,]+0(px)?[ ,]+0(px)?\s*\)$/.test(cs.clip) || /inset\(\s*(50|100)%/.test(cs.clipPath);
    const tiny = r.width <= 1 && r.height <= 1;
    return tiny || (clipRect && (cs.position === 'absolute' || cs.position === 'fixed') && r.width <= 2 && r.height <= 2);
  };
  // The effective hit area: the element's box united with its ::before / ::after boxes when those extend it (the common
  // "stretched link" and "expanded tap area" tricks). A pseudo box is read from its computed style; only an absolutely placed one
  // whose containing block is the element itself (the element is positioned) is resolved, which is where those tricks live.
  const px = v => (v && v !== 'auto' && v !== 'normal' ? parseFloat(v) : NaN);
  const pseudoBox = (el, which, r) => {
    const ps = getComputedStyle(el, which);
    if (ps.content === 'none' || ps.content === 'normal' || ps.display === 'none' || ps.pointerEvents === 'none' || ps.visibility === 'hidden') return null;
    if (ps.position !== 'absolute' && ps.position !== 'fixed') return null;
    if (getComputedStyle(el).position === 'static' && ps.position === 'absolute') return null;
    const w = px(ps.width);
    const h = px(ps.height);
    if (!(w > 0) || !(h > 0)) return null;
    const es = getComputedStyle(el);
    const left = px(ps.left);
    const right = px(ps.right);
    const top = px(ps.top);
    const bottom = px(ps.bottom);
    let x = !Number.isNaN(left) ? r.left + px(es.borderLeftWidth) + left : !Number.isNaN(right) ? r.right - px(es.borderRightWidth) - right - w : r.left;
    let y = !Number.isNaN(top) ? r.top + px(es.borderTopWidth) + top : !Number.isNaN(bottom) ? r.bottom - px(es.borderBottomWidth) - bottom - h : r.top;
    const t = /^matrix\(([^)]+)\)$/.exec(ps.transform || '');
    if (t) {
      const parts = t[1].split(',').map(Number);
      x += parts[4] || 0;
      y += parts[5] || 0;
    }
    return { left: x, top: y, right: x + w, bottom: y + h };
  };
  const effectiveBox = (el, r) => {
    let box = { left: r.left, top: r.top, right: r.right, bottom: r.bottom };
    for (const which of ['::before', '::after']) {
      const p = pseudoBox(el, which, r);
      if (p) box = { left: Math.min(box.left, p.left), top: Math.min(box.top, p.top), right: Math.max(box.right, p.right), bottom: Math.max(box.bottom, p.bottom) };
    }
    return box;
  };
  const small = [];
  let checked = 0;
  let underMinRaw = 0;
  let ignoredSrOnly = 0;
  for (const el of document.querySelectorAll(sel)) {
    if (el.disabled) continue;
    const r0 = el.getBoundingClientRect();
    if (r0.width > 0 && r0.height > 0 && srOnly(el)) {
      ignoredSrOnly++;
      continue;
    }
    if (!shown(el)) continue;
    checked++;
    const r = el.getBoundingClientRect();
    const eb = effectiveBox(el, r);
    const effW = eb.right - eb.left;
    const effH = eb.bottom - eb.top;
    const rawSmall = r.width < minTap || r.height < minTap;
    if (rawSmall) underMinRaw++;
    if (effW < minTap || effH < minTap) {
      const inline = el.tagName === 'A' && getComputedStyle(el).display === 'inline';
      small.push({ el: label(el), width: Math.round(r.width), height: Math.round(r.height), effectiveWidth: Math.round(effW), effectiveHeight: Math.round(effH), inline });
    }
  }
  return {
    innerWidth: window.innerWidth,
    layoutWidth: vw,
    scrollWidth: doc.scrollWidth,
    overflow: doc.scrollWidth > vw,
    offenders,
    // underMin = by the EFFECTIVE hit area (element + extending pseudo-elements); underMinRaw = by the element box alone
    tapTargets: { checked, underMin: small.length, underMinRaw, ignoredSrOnly, minPx: minTap, items: small.slice(0, 60) },
  };
}

function loadPlaywright(env = process.env) {
  const dirs = [env.QA_PLAYWRIGHT_DIR, '/opt/homebrew/lib/node_modules', '/usr/local/lib/node_modules', path.join(os.homedir(), '.npm-global/lib/node_modules')].filter(Boolean);
  for (const d of dirs) {
    try {
      return createRequire(path.join(d, 'x.js'))('playwright');
    } catch {
      /* next */
    }
  }
  try {
    return createRequire(import.meta.url)('playwright');
  } catch {
    throw new Error('playwright is not installed (npm i -g playwright && playwright install chromium)');
  }
}

/** Playwright's own browser when installed; else any headless shell already in the cache (the library and the cached build can differ). */
function chromiumPath(chromium, env = process.env) {
  if (env.QA_CHROMIUM_PATH) return env.QA_CHROMIUM_PATH;
  try {
    if (fs.existsSync(chromium.executablePath())) return undefined;
  } catch {
    /* fall through to the cache scan */
  }
  const cache = path.join(os.homedir(), 'Library', 'Caches', 'ms-playwright');
  if (!fs.existsSync(cache)) return undefined;
  for (const d of fs.readdirSync(cache).filter(n => n.startsWith('chromium_headless_shell-')).sort().reverse()) {
    for (const sub of fs.readdirSync(path.join(cache, d)).filter(n => n.startsWith('chrome-headless-shell'))) {
      const bin = path.join(cache, d, sub, 'chrome-headless-shell');
      if (fs.existsSync(bin)) return bin;
    }
  }
  return undefined;
}

/**
 * Self-check for the overflow measurement: loads `html` (never a URL) at `width` in the same browser setup and measures it.
 * A page wider than the width MUST report overflow; the tests use it with a fixture 600 px wide at 390.
 */
export async function measureFixture(html, width = 390) {
  const { chromium } = loadPlaywright();
  const executablePath = chromiumPath(chromium);
  const browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  try {
    const ctx = await browser.newContext(viewportOptions(width));
    const page = await ctx.newPage();
    await page.setContent(html);
    return await page.evaluate(measurePage, { minTap: MIN_TAP, width });
  } finally {
    await browser.close();
  }
}

/** Runs `fn(page)` on a fixture page (HTML, never a URL) in the same browser setup; the tests use it for the click helpers. */
export async function withFixturePage(html, width, fn) {
  const { chromium } = loadPlaywright();
  const executablePath = chromiumPath(chromium);
  const browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  try {
    const ctx = await browser.newContext(viewportOptions(width));
    const page = await ctx.newPage();
    await page.setContent(html);
    return await fn(page);
  } finally {
    await browser.close();
  }
}

/**
 * A phone-width viewport WITHOUT mobile emulation's zoom-out: with `isMobile` a page wider than the device is scaled down to fit and
 * `innerWidth` follows, so overflow would read as "no". Touch stays on.
 */
function viewportOptions(width) {
  return { viewport: { width, height: 844 }, deviceScaleFactor: 2, isMobile: false, hasTouch: true };
}

/**
 * Declines the cookie banner with its privacy-preserving choice before anything is measured (it overlays the bottom of a phone screen and
 * hides buttons from a click). Returns 'declined' | 'none' | 'still-visible'. Never accepts or customises. The click is made with the
 * read-only gate closed: if the site records the choice with a POST, that POST is aborted and the banner may stay (reported).
 */
export async function dismissCookieBanner(page) {
  try {
    const btn = page.locator(COOKIE_REGION).getByRole('button', { name: DECLINE_COOKIES_NAME }).first();
    if (!(await btn.isVisible({ timeout: 1500 }).catch(() => false))) return 'none';
    await btn.click({ timeout: 5000 });
    await page.waitForTimeout(400);
    return (await btn.isVisible().catch(() => false)) ? 'still-visible' : 'declined';
  } catch {
    return 'none';
  }
}

/** A required option (size, colour...) that blocks the add button: picks the FIRST in-stock choice. Returns true when it picked one. */
export async function pickFirstInStockOption(page) {
  const select = page.locator('select:not([disabled])').first();
  if (await select.count()) {
    const value = await select.evaluate(el => [...el.options].find(o => !o.disabled && o.value)?.value ?? null).catch(() => null);
    if (value) {
      await select.selectOption(value, { timeout: 4000 });
      return true;
    }
  }
  const choice = page.locator('[role=radio]:not([disabled]):not([aria-disabled=true]):not([aria-checked=true]), input[type=radio]:not([disabled]):not(:checked), button[aria-pressed=false]:not([disabled]):not([aria-label*="مفضلة"]):not([aria-label*=wish i]):not([aria-label*=favou?rite i]):not([aria-label*=compare i])').first();
  if (await choice.count()) {
    await choice.scrollIntoViewIfNeeded({ timeout: 4000 }).catch(() => undefined);
    await choice.click({ timeout: 4000 });
    return true;
  }
  return false;
}

async function run(plan) {
  const { chromium } = loadPlaywright();
  const executablePath = chromiumPath(chromium);
  const browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  const consoleErrors = [];
  const blocked = [];
  const hops = [];
  try {
    const ctx = await browser.newContext({
      ...viewportOptions(plan.width),
      locale: LANGS[plan.lang].locale,
      extraHTTPHeaders: { 'Accept-Language': LANGS[plan.lang].accept },
      acceptDownloads: false,
      ...(plan.state ? { storageState: plan.state } : {}),
    });
    const gate = { cart: Boolean(plan.cartProduct), phase: 'idle', writesLeft: MAX_CART_WRITES };
    const cartWrites = [];
    await ctx.route('**/*', route => {
      const req = route.request();
      const v = requestVerdict(req.method(), req.url(), gate);
      if (v.verdict === 'block') {
        blocked.push(`${req.method()} ${new URL(req.url()).host}`);
        return route.abort('blockedbyclient');
      }
      if (!READ_ONLY_METHODS.has(req.method())) {
        gate.writesLeft--;
        const u = new URL(req.url());
        cartWrites.push(`${req.method()} ${u.host}${u.pathname}`);
      }
      if (req.isNavigationRequest() && req.frame() === page.mainFrame() && !hostAllowed(new URL(req.url()).hostname)) {
        blocked.push(`navigation ${new URL(req.url()).host}`);
        return route.abort('blockedbyclient');
      }
      return route.continue();
    });
    const page = await ctx.newPage();
    // our own aborts (a POST the page tried, e.g. an analytics beacon) are listed under blockedRequests, not as page errors
    const ours = /blocked_by_client|blockedbyclient/i;
    page.on('console', m => m.type() === 'error' && !ours.test(m.text()) && consoleErrors.push({ type: 'console', text: m.text().slice(0, 300) }));
    page.on('pageerror', e => consoleErrors.push({ type: 'pageerror', text: String(e.message).slice(0, 300) }));
    page.on('requestfailed', r => {
      if (!ours.test(r.failure()?.errorText || '')) consoleErrors.push({ type: 'requestfailed', text: `${r.method()} ${r.url().slice(0, 200)}` });
    });
    // Playwright does not call route handlers for REDIRECTED requests, so a 3xx to another host is not stopped by the route above.
    // Every main-frame request and response is recorded here; the run stops the moment one is off the allow-list, and the final
    // page and every frame are checked again after the load.
    const offList = new Set();
    const note = url => {
      hops.push(url);
      for (const h of offListHosts([url])) offList.add(h);
    };
    page.on('request', r => {
      if (r.isNavigationRequest() && r.frame() === page.mainFrame()) note(r.url());
    });
    page.on('response', r => {
      if (r.request().frame() !== page.mainFrame() || !r.request().isNavigationRequest()) return;
      const loc = r.status() >= 300 && r.status() < 400 ? r.headers()['location'] : null;
      if (loc) {
        try {
          note(new URL(loc, r.url()).href);
        } catch {
          /* an unparsable Location is not followed */
        }
      }
    });
    // The allow-list binds the MAIN frame and its redirect chain. A child frame (a map, a payment widget) may load from another host:
    // it is reported under thirdPartyFrames, never a failure. The read-only rule (no non-GET request) still covers every frame.
    const thirdParty = new Set();
    const noteFrame = f => {
      const isMain = f === page.mainFrame();
      const v = frameVerdict(isMain, f.url());
      if (isMain) note(f.url());
      else for (const h of v.hosts) thirdParty.add(h);
    };
    page.on('framenavigated', noteFrame);
    let resp = null;
    try {
      resp = await page.goto(plan.url, { waitUntil: 'networkidle', timeout: 45000 });
    } catch (e) {
      if (offList.size === 0) throw e;
    }
    for (const f of page.frames()) noteFrame(f);
    if (offList.size > 0) {
      await page.close().catch(() => undefined);
      throw new Error(`redirected off the allow-list: ${[...offList].join(', ')} (hops: ${hops.slice(0, 8).join(' -> ')}); nothing measured`);
    }
    const cookieBanner = await dismissCookieBanner(page);
    const m = await page.evaluate(measurePage, { minTap: MIN_TAP, width: plan.width });
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const base = path.join(plan.out, `qa-viewport-${plan.host}-${plan.width}-${plan.lang}-${stamp}`);
    fs.mkdirSync(plan.out, { recursive: true });
    await page.screenshot({ path: `${base}.png`, fullPage: true });
    const report = { url: plan.url, finalUrl: page.url(), status: resp?.status() ?? null, width: plan.width, lang: plan.lang, at: new Date().toISOString(), png: `${base}.png`, cookieBanner, ...m, consoleErrors, blockedRequests: blocked, thirdPartyFrames: [...thirdParty] };
    if (plan.cartProduct) {
      // The cart run (QA store only): the product page's own add button is clicked ONCE, in the add phase (the gate lets only the
      // store's cart items/sync request through); then /cart and /checkout are opened (GET) and measured. No order is placed:
      // checkout/order/payment requests are blocked by requestVerdict in every phase, and nothing on /checkout is clicked or typed.
      const origin = new URL(plan.url).origin;
      const cart = { product: plan.cartProduct, clicked: false, added: false, error: null, allowedWrites: cartWrites, pages: [] };
      report.cart = cart;
      try {
        await page.goto(origin + plan.cartProduct, { waitUntil: 'networkidle', timeout: 45000 });
        cart.cookieBanner = await dismissCookieBanner(page);
        const btn = page.getByRole('button', { name: ADD_BUTTON_NAME }).first();
        // A required option (size, colour) keeps the add button disabled ("غير متوفر" / "Out of stock") until one is chosen: pick the first in-stock one.
        if (!(await btn.isVisible({ timeout: 3000 }).catch(() => false))) {
          cart.optionPicked = await pickFirstInStockOption(page).catch(() => false);
          if (cart.optionPicked) await page.waitForTimeout(600);
        }
        if (!(await btn.isVisible({ timeout: 3000 }).catch(() => false))) {
          const gone = page.getByRole('button', { name: UNAVAILABLE_BUTTON_NAME }).first();
          throw new Error(
            (await gone.isVisible().catch(() => false))
              ? `the product cannot be bought: its button reads "${(await gone.innerText().catch(() => '')).trim()}" (disabled)${cart.optionPicked ? '' : ' and no option is in stock'}`
              : 'no add-to-cart button was found on the product page'
          );
        }
        gate.phase = 'add';
        try {
          // The response is awaited explicitly (the page was already idle, so a network-idle wait would return at once).
          const answered = page.waitForResponse(r => isCartAddRequest(r.request().method(), r.url()), { timeout: 10000 });
          answered.catch(() => undefined); // a timeout is read below; never an unhandled rejection
          await btn.scrollIntoViewIfNeeded({ timeout: 4000 }).catch(() => undefined);
          await btn.click({ timeout: 8000 });
          cart.clicked = true;
          const res = await answered.catch(() => null);
          Object.assign(cart, cartAddVerdict(res ? res.status() : null));
        } finally {
          gate.phase = 'idle';
        }
      } catch (e) {
        cart.added = false;
        cart.error = `add to cart failed: ${String(e.message).split('\n')[0]}`;
      }
      if (!cart.added) {
        // Never measure an empty cart as if it were full: the run says it failed and /cart and /checkout are not opened.
        cart.failed = true;
        report.cartRunFailed = true;
        for (const name of ['cart', 'checkout']) cart.pages.push({ name, error: 'skipped: the cart add did not succeed, so the page would be an empty cart' });
      }
      for (const name of cart.failed ? [] : ['cart', 'checkout']) {
        try {
          const before = offList.size;
          await page.goto(`${origin}/${name}`, { waitUntil: 'networkidle', timeout: 45000 }).catch(e => {
            if (offList.size === before) throw e;
          });
          if (offList.size > before) throw new Error(`redirected off the allow-list: ${[...offList].join(', ')}; nothing measured`);
          const pm = await page.evaluate(measurePage, { minTap: MIN_TAP, width: plan.width });
          const png = `${base}-${name}.png`;
          await page.screenshot({ path: png, fullPage: true });
          cart.pages.push({ name, finalUrl: page.url(), png, ...pm });
        } catch (e) {
          cart.pages.push({ name, error: String(e.message).split('\n')[0] });
        }
      }
    }
    fs.writeFileSync(`${base}.json`, JSON.stringify(report, null, 2));
    return { report, json: `${base}.json` };
  } finally {
    await browser.close();
  }
}

async function main() {
  let plan;
  try {
    plan = parseArgs(process.argv.slice(2));
  } catch (e) {
    if (e instanceof Refused) {
      console.error(`qa-viewport: refused: ${e.message}`);
      process.exit(2);
    }
    throw e;
  }
  if (plan.checkOnly) {
    console.log(JSON.stringify(plan));
    return;
  }
  try {
    const { report, json } = await run(plan);
    console.log(`qa-viewport ${report.url} @${report.width} ${report.lang}: status ${report.status}; overflow ${report.overflow ? `YES (scrollWidth ${report.scrollWidth} > ${report.layoutWidth}, ${report.offenders.length} element(s))` : 'no'}; tap targets under ${MIN_TAP}px ${report.tapTargets.underMin}/${report.tapTargets.checked} effective (${report.tapTargets.underMinRaw} raw, ${report.tapTargets.ignoredSrOnly} sr-only ignored); console errors ${report.consoleErrors.length}`);
    if (report.cart) {
      console.log(`cart: ${report.cart.failed ? 'RUN FAILED - ' : ''}${report.cart.product} clicked ${report.cart.clicked} added ${report.cart.added}${report.cart.status ? ` (status ${report.cart.status})` : ''}${report.cart.error ? ` (${report.cart.error})` : ''}`);
      for (const p of report.cart.pages) console.log(p.error ? `  ${p.name}: ${p.error}` : `  ${p.name}: overflow ${p.overflow ? 'YES' : 'no'}; tap targets under ${MIN_TAP}px ${p.tapTargets.underMin}/${p.tapTargets.checked} effective (${p.tapTargets.underMinRaw} raw)`);
    }
    console.log(`png:  ${report.png}`);
    console.log(`json: ${json}`);
  } catch (e) {
    console.error(`qa-viewport: failed: ${e.message}`);
    process.exit(3);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) await main();
export const _file = fileURLToPath(import.meta.url);
