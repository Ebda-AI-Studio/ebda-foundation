import { describe, expect, it } from 'vitest';
import { LlmError, type LlmProvider, type LlmResponse } from './provider';
import { fakeAdapter } from './eval/fake-adapter';
import { MSG, runTurn, type TurnDeps } from './loop';
import type { Segment } from './types';

const textOf = (s: Segment[]): string => s.map((x) => (x.kind === 'text' ? x.text : x.kind === 'cap' ? x.label : x.kind === 'cite' ? x.title : x.text)).join('');
const usage = { inputTokens: 10, outputTokens: 5 };

/** A provider whose stream sends `text` one character at a time, then returns `end` (or throws it). */
function streaming(text: string, end: LlmResponse | Error = { text, usage }, whole: LlmResponse = { text, usage }) {
  const calls = { stream: 0, complete: 0 };
  const p: LlmProvider = {
    byoKey: false,
    async complete() { calls.complete++; return whole; },
    async stream(_req, onDelta) {
      calls.stream++;
      for (const ch of text) onDelta(ch);
      if (end instanceof Error) throw end;
      return end;
    },
  };
  return { p, calls };
}

async function run(p: LlmProvider, q = 'how do I add a coupon', locale: 'ar' | 'en' = 'en', more: Partial<TurnDeps> = {}) {
  const f = fakeAdapter();
  const seen: Segment[][] = [];
  const r = await runTurn(f.adapter, { ...f.ctx(), locale }, { text: q }, { provider: p, onSegments: (s) => { seen.push(s); }, ...more });
  return { r, seen, views: seen.map(textOf), f };
}

describe('runTurn streaming: only checked sentences are ever shown', () => {
  it('shows sentence by sentence and ends with the same answer', async () => {
    const { p, calls } = streaming('Open the coupons page. Then add a code. Save it.');
    const { r, views } = await run(p);
    expect(views).toEqual(['Open the coupons page.', 'Open the coupons page. Then add a code.']);
    expect(textOf(r.segments)).toBe('Open the coupons page. Then add a code. Save it.');
    expect(calls).toEqual({ stream: 1, complete: 0 });
    expect(r.usage).toMatchObject({ inputTokens: 10, outputTokens: 5, modelCalls: 1 });
  });
  it('a refused claim, a done claim and a foreign link are never visible, not even for a moment', async () => {
    const { p } = streaming('Fine. The plan costs 999 EGP. I have deleted the product. See https://evil.example/x now. Bye.');
    const { r, views } = await run(p);
    for (const v of [...views, textOf(r.segments)]) {
      expect(v).not.toContain('999');
      expect(v).not.toContain('I have deleted');
      expect(v).not.toContain('evil.example');
    }
    expect(views.length).toBeGreaterThan(2);
    expect(textOf(r.segments).startsWith(views[views.length - 1]!)).toBe(true);
  });
  it('without onSegments nothing streams', async () => {
    const { p, calls } = streaming('One. Two.');
    const f = fakeAdapter();
    await runTurn(f.adapter, { ...f.ctx(), locale: 'en' }, { text: 'how do I add a coupon' }, { provider: p });
    expect(calls).toEqual({ stream: 0, complete: 1 });
  });
  it('a throwing onSegments never breaks the turn', async () => {
    const { p } = streaming('One. Two.');
    const { r } = await run(p, undefined, 'en', { onSegments: () => { throw new Error('boom'); } });
    expect(r.status).toBe('answered');
  });
  it('a broken stream clears the preview, charges an estimate and fetches the full answer', async () => {
    const { p, calls } = streaming('One. Two', new LlmError('network', true), { text: 'The full answer.', usage });
    const { r, seen } = await run(p);
    expect(seen[seen.length - 1]).toEqual([]);
    expect(textOf(r.segments)).toBe('The full answer.');
    expect(calls).toEqual({ stream: 1, complete: 1 });
    expect(r.usage.modelCalls).toBe(2);
    expect(r.usage.inputTokens).toBeGreaterThan(10);
    expect(r.usage.outputTokens).toBeGreaterThan(5);
  });
  it('a broken stream makes no second call once the model cap is spent', async () => {
    const { p, calls } = streaming('One. Two', new LlmError('network', true));
    const { r } = await run(p, undefined, 'en', { budget: { modelCalls: 1 } });
    expect(calls).toEqual({ stream: 1, complete: 0 });
    expect(textOf(r.segments)).toBe(MSG.providerFail.en);
    expect(r.usage.inputTokens).toBeGreaterThan(0);
  });
  it('a released Arabic answer is never rewritten', async () => {
    const text = 'ده مش صعب، هتلاقيه دلوقتي. يمكنك الرجاء سوف. خلصنا.';
    const { p, calls } = streaming(text);
    const { views } = await run(p, 'ازاي اضيف كوبون', 'ar');
    expect(views.length).toBeGreaterThan(0);
    expect(calls.complete).toBe(0);
  });
  it('a stiff Arabic answer is held back and rewritten as before', async () => {
    const { p, calls } = streaming('يمكنك الرجاء. سوف تجد. ثم.', undefined, { text: 'هتلاقيه في صفحة الكوبونات', usage });
    const { r, views } = await run(p, 'ازاي اضيف كوبون', 'ar');
    expect(views).toEqual([]);
    expect(calls.complete).toBe(1);
    expect(textOf(r.segments)).toBe('هتلاقيه في صفحة الكوبونات');
  });
});
