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
// READ-ONLY by construction: the page is only navigated and measured. It never clicks, types or submits; every request that is not
// GET/HEAD/OPTIONS is aborted, and a main-frame navigation to a host off the allow-list is aborted.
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

const KNOWN = new Set(['url', 'width', 'lang', 'state', 'out', 'check-only']);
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
  return { url: url.href, host: url.hostname, width, lang, state: checkState(o.state, env), out: checkOut(o.out, env), checkOnly: Boolean(o['check-only']) };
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
  const small = [];
  let checked = 0;
  for (const el of document.querySelectorAll(sel)) {
    if (!shown(el) || el.disabled) continue;
    checked++;
    const r = el.getBoundingClientRect();
    if (r.width < minTap || r.height < minTap) {
      const inline = el.tagName === 'A' && getComputedStyle(el).display === 'inline';
      small.push({ el: label(el), width: Math.round(r.width), height: Math.round(r.height), inline });
    }
  }
  return {
    innerWidth: window.innerWidth,
    layoutWidth: vw,
    scrollWidth: doc.scrollWidth,
    overflow: doc.scrollWidth > vw,
    offenders,
    tapTargets: { checked, underMin: small.length, minPx: minTap, items: small.slice(0, 60) },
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

/**
 * A phone-width viewport WITHOUT mobile emulation's zoom-out: with `isMobile` a page wider than the device is scaled down to fit and
 * `innerWidth` follows, so overflow would read as "no". Touch stays on.
 */
function viewportOptions(width) {
  return { viewport: { width, height: 844 }, deviceScaleFactor: 2, isMobile: false, hasTouch: true };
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
    await ctx.route('**/*', route => {
      const req = route.request();
      if (!READ_ONLY_METHODS.has(req.method())) {
        blocked.push(`${req.method()} ${new URL(req.url()).host}`);
        return route.abort('blockedbyclient');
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
    const m = await page.evaluate(measurePage, { minTap: MIN_TAP, width: plan.width });
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const base = path.join(plan.out, `qa-viewport-${plan.host}-${plan.width}-${plan.lang}-${stamp}`);
    fs.mkdirSync(plan.out, { recursive: true });
    await page.screenshot({ path: `${base}.png`, fullPage: true });
    const report = { url: plan.url, finalUrl: page.url(), status: resp?.status() ?? null, width: plan.width, lang: plan.lang, at: new Date().toISOString(), png: `${base}.png`, ...m, consoleErrors, blockedRequests: blocked, thirdPartyFrames: [...thirdParty] };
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
    console.log(`qa-viewport ${report.url} @${report.width} ${report.lang}: status ${report.status}; overflow ${report.overflow ? `YES (scrollWidth ${report.scrollWidth} > ${report.layoutWidth}, ${report.offenders.length} element(s))` : 'no'}; tap targets under ${MIN_TAP}px ${report.tapTargets.underMin}/${report.tapTargets.checked}; console errors ${report.consoleErrors.length}`);
    console.log(`png:  ${report.png}`);
    console.log(`json: ${json}`);
  } catch (e) {
    console.error(`qa-viewport: failed: ${e.message}`);
    process.exit(3);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) await main();
export const _file = fileURLToPath(import.meta.url);
