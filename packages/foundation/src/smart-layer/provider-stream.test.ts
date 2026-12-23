import { describe, expect, it } from 'vitest';
import { LlmError, WorkersAiProvider, type LlmRequest } from './provider';

const req: LlmRequest = { system: 's', messages: [{ role: 'user', content: 'q' }], tools: [], maxTokens: 50 };
const sse = (events: unknown[], size = 3, done = true): ReadableStream<Uint8Array> => {
  const bytes = new TextEncoder().encode(events.map((e) => `data: ${JSON.stringify(e)}\n\n`).join('') + (done ? 'data: [DONE]\n\n' : ''));
  let i = 0;
  return new ReadableStream({ pull(c) { if (i >= bytes.length) return c.close(); c.enqueue(bytes.slice(i, (i += size))); } });
};
const chunk = (delta: unknown, extra: object = {}) => ({ choices: [{ index: 0, delta }], ...extra });
const stream = async (result: unknown) => {
  const seen: string[] = [];
  const p = new WorkersAiProvider({ run: async () => result }, 'm');
  const r = await p.stream(req, (d) => seen.push(d));
  return { r, text: seen.join('') };
};

describe('WorkersAiProvider.stream', () => {
  it('keeps Arabic whole across byte chunks and reads the usage', async () => {
    const { r, text } = await stream(sse([chunk({ content: 'أهلا ' }), chunk({ content: 'بيك' }, { usage: { prompt_tokens: 7, completion_tokens: 2 } })], 1));
    expect(text).toBe('أهلا بيك');
    expect(r).toEqual({ text: 'أهلا بيك', usage: { inputTokens: 7, outputTokens: 2 } });
  });
  it('reads the older response shape', async () => {
    expect((await stream(sse([{ response: 'a' }, { response: 'b' }]))).r.text).toBe('ab');
  });
  it('never emits a think block, even split across chunks', async () => {
    const { text } = await stream(sse([chunk({ content: '<thi' }), chunk({ content: 'nk>secret' }), chunk({ content: '</think>Hi' })]));
    expect(text).toBe('Hi');
  });
  it('joins a tool call sent in pieces', async () => {
    const { r } = await stream(sse([chunk({ tool_calls: [{ index: 0, id: 'a', function: { name: 'count_orders', arguments: '{"x":' } }] }), chunk({ tool_calls: [{ index: 0, function: { arguments: '1}' } }] })]));
    expect(r.toolCalls).toEqual([{ id: 'a', name: 'count_orders', arguments: { x: 1 } }]);
  });
  it('a stream that stops short or says nothing is an error', async () => {
    await expect(stream(sse([chunk({ content: 'half' })], 3, false))).rejects.toBeInstanceOf(LlmError);
    await expect(stream(sse([]))).rejects.toBeInstanceOf(LlmError);
  });
  it('a binding that ignores stream and answers at once still works', async () => {
    const { r, text } = await stream({ response: 'whole' });
    expect(r.text).toBe('whole');
    expect(text).toBe('');
  });
});
