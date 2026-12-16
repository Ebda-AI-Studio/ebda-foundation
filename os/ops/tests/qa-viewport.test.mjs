// qa-viewport unit tests that need no browser (redirect rule), plus the overflow self-check that does (QA_VIEWPORT_BROWSER=1).
import assert from 'node:assert';
import { hostAllowed, offListHosts, frameVerdict, measureFixture } from '../qa-viewport.mjs';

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
  console.log('PASS: overflow self-check (wide fixture reports overflow, fitting and scroller fixtures do not)');
} else {
  console.log('SKIP: overflow self-check (set QA_VIEWPORT_BROWSER=1 with Chromium)');
}
