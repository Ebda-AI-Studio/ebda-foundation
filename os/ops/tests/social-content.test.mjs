// social-content.mjs pure parts: Cairo slots + ids, topic choice, template escaping, prompt rules, model-output parsing.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { askCopy, buildPrompt, cairoToUtc, claudeArgs, parseClaudeJson, renderHtml, slotsFor, topicFor } from '../social/social-content.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const config = JSON.parse(readFileSync(join(HERE, '../social/social.config.json'), 'utf8'));

test('Cairo wall clock -> UTC, winter (UTC+2) and summer time (UTC+3)', () => {
  assert.equal(new Date(cairoToUtc(2026, 11, 17, 17, 0)).toISOString(), '2026-11-17T15:00:00.000Z');
  assert.equal(new Date(cairoToUtc(2026, 7, 14, 17, 0)).toISOString(), '2026-07-14T14:00:00.000Z');
});

test('slots: only facebook + linkedin, ids match the brain format, inside the 1-8 day horizon, a week gives the configured cadence', () => {
  const now = Date.UTC(2026, 10, 11, 2, 0);
  const s = slotsFor(config, now);
  assert.ok(s.length > 0);
  for (const x of s) {
    assert.match(x.id, /^(whisky11|ebda)-(facebook|linkedin)-\d{12}$/);
    assert.ok(['facebook', 'linkedin'].includes(x.network));
    assert.ok(x.scheduledAt > now && x.scheduledAt < now + 9 * 86_400_000);
  }
  // 7 consecutive days contain every cadence slot exactly once
  const week = slotsFor({ ...config, horizonDays: { min: 2, max: 8 } }, now);
  const expected = Object.values(config.brands).reduce((n, b) => n + b.cadence.facebook.length + b.cadence.linkedin.length, 0);
  assert.equal(week.length, expected);
  assert.ok(week.some((x) => x.id === 'whisky11-linkedin-202611171500')); // Tue 17 Nov 15:00 Cairo
  assert.equal(new Set(week.map((x) => x.id)).size, week.length);
});

test('topic choice is deterministic per slot id', () => {
  const b = config.brands.whisky11;
  assert.equal(topicFor(b, 'whisky11-facebook-202611171700'), topicFor(b, 'whisky11-facebook-202611171700'));
});

test('templates: copy is HTML-escaped; Ebda renders right-to-left Arabic', () => {
  const t = readFileSync(join(HERE, '../social/templates/ebda.html'), 'utf8');
  const html = renderHtml(t, { headline: '<script>x</script>', sub: 'a & b', lang: 'ar', dir: 'rtl' });
  assert.ok(!html.includes('<script>x'));
  assert.ok(html.includes('&#60;script&#62;') && html.includes('a &#38; b'));
  assert.ok(html.includes('dir="rtl"'));
  // the old orange brand hex is assembled at runtime so the repo's predecessor-string guard stays meaningful
  const oldOrange = new RegExp(`${'ff'}${'6e01'}|:\\s*orange`, 'i');
  assert.ok(!oldOrange.test(t), 'Ebda template must not use orange');
});

test('the prompt carries the hard rules, only the configured facts, and the edit note on a rewrite', () => {
  const p = buildPrompt(config.brands.ebda, 'facebook', 'x', { text: 'old', note: 'shorter' });
  assert.match(p, /no emojis/);
  assert.match(p, /no numbers, percentages/);
  assert.match(p, /Egyptian Arabic first/);
  assert.match(p, /cash on delivery and InstaPay/);
  assert.match(p, /Ahmad asked for this change: shorter/);
});

test('model output: JSON inside the result (fenced or not) parses; missing fields throw', () => {
  const o = parseClaudeJson(JSON.stringify({ result: '```json\n{"headline":"h","sub":"s","text":"t","altText":"a"}\n```' }));
  assert.equal(o.text, 't');
  assert.throws(() => parseClaudeJson(JSON.stringify({ result: '{"headline":"h"}' })), /missing sub/);
});

test('a claude error answer (is_error) fails loudly instead of parsing', () => {
  assert.throws(() => parseClaudeJson(JSON.stringify({ is_error: true, result: 'Not logged in · Please run /login' })), /claude: Not logged in/);
});

const GOOD = JSON.stringify({ result: '{"headline":"h","sub":"s","text":"t","altText":"a"}' });
const answers = (...outs) => {
  const prompts = [];
  return { prompts, run: (p) => (prompts.push(p), outs[prompts.length - 1]) };
};

test('an answer with no post is asked once more, and the reason shows what came back', () => {
  const a = answers(JSON.stringify({ result: 'Ahmad, which topic?' }), GOOD);
  assert.equal(askCopy(a.run, 'P').text, 't');
  assert.equal(a.prompts.length, 2);
  assert.match(a.prompts[1], /no JSON object in the model output: "Ahmad, which topic\?"/);
});

test('two unusable answers fail; a claude error is not asked again', () => {
  const bad = answers(JSON.stringify({ result: 'no' }), JSON.stringify({ result: '{"headline": }' }), GOOD);
  assert.throws(() => askCopy(bad.run, 'P'), /not valid JSON/);
  assert.equal(bad.prompts.length, 2);
  const down = answers(JSON.stringify({ is_error: true, result: 'Not logged in' }), GOOD);
  assert.throws(() => askCopy(down.run, 'P'), /claude: Not logged in/);
  assert.equal(down.prompts.length, 1);
});

test('the model call runs without hooks or MCP servers, prompt right after -p', () => {
  const a = claudeArgs('P');
  assert.deepEqual(a.slice(0, 2), ['-p', 'P']);
  assert.ok(a.includes('{"disableAllHooks":true}') && a.includes('--strict-mcp-config'));
});
