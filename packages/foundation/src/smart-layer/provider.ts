/**
 * The model boundary of the Smart Layer (plan 4 Task A10). The loop only knows `LlmProvider`; Workers AI is the only provider
 * the engine ships (spec 6.2). Moved from Ebda Chat `src/core/ai/provider.ts` without the Zod parsing (engine rule: no deps) and
 * without the OpenAI-compatible BYOK provider, which stays in Chat. Providers never carry a prompt, a reply or a key in an error.
 */
export type ToolDef = { name: string; description: string; parameters: Record<string, unknown> };
export type ToolCall = { id: string; name: string; arguments: unknown };
export type ChatTurn =
  | { role: 'user'; content: string }
  | { role: 'assistant'; content: string; toolCalls?: ToolCall[] }
  | { role: 'tool'; toolCallId: string; name: string; content: string };

export type LlmRequest = { system: string; messages: ChatTurn[]; tools: ToolDef[]; maxTokens: number; model?: string };
export type LlmResponse = { text?: string; toolCalls?: ToolCall[]; usage: { inputTokens: number; outputTokens: number } };

export interface LlmProvider {
  readonly byoKey: boolean;
  complete(req: LlmRequest): Promise<LlmResponse>;
  /** Optional: the same answer, with `onDelta` called for each new piece of visible text as the model writes it. A broken stream throws. */
  stream?(req: LlmRequest, onDelta: (text: string) => void): Promise<LlmResponse>;
}

export type LlmErrorKind = 'timeout' | 'network' | 'rate_limited' | 'http' | 'bad_response' | 'unconfigured';
/** Never carries a response body or prompt text: the message is a fixed phrase. */
export class LlmError extends Error {
  readonly kind: LlmErrorKind;
  readonly retryable: boolean;
  readonly status?: number;
  constructor(kind: LlmErrorKind, retryable: boolean, status?: number) {
    super(`llm ${kind}${status ? ` ${status}` : ''}`);
    this.kind = kind;
    this.retryable = retryable;
    this.status = status;
    this.name = 'LlmError';
  }
}

/** The slice of the `AI` binding the engine uses. */
export type AiBinding = { run(model: string, inputs: Record<string, unknown>): Promise<unknown> };

/** Reasoning models put scratch work in think blocks; a merchant must never see it. */
export const stripThinking = (s: string): string => s.replace(/<think>[\s\S]*?<\/think>/gi, '').trim();

/**
 * A tool name comes from the model, so it is untrusted text. Only a plain snake_case identifier is kept; anything else (a secret, a customer's words,
 * a very long string) becomes the fixed name `invalid_name` everywhere: the tool message, the audit row and the reporter (D09-087).
 */
const TOOL_NAME = /^[a-z][a-z0-9_]{0,63}$/;
export const safeToolName = (name: string): string => (TOOL_NAME.test(name) ? name : 'invalid_name');

const isObj = (x: unknown): x is Record<string, unknown> => typeof x === 'object' && x !== null && !Array.isArray(x);

const parseArgs = (raw: unknown): unknown => {
  if (typeof raw !== 'string') return raw ?? {};
  try {
    return JSON.parse(raw || '{}') as unknown;
  } catch {
    return { __unparseable: true };
  }
};

// An assistant turn that only calls tools has NO text. Workers AI's chat schema rejects `content: null` (HTTP 400 code 5006, measured 2026-11-17 on
// the Llama 3.3 70B fast model), which turned every tool-using turn into a provider error; an empty string is accepted by Workers AI and OpenAI alike.
function toWire(req: LlmRequest): Array<Record<string, unknown>> {
  const out: Array<Record<string, unknown>> = [{ role: 'system', content: req.system }];
  for (const m of req.messages) {
    if (m.role === 'user') out.push({ role: 'user', content: m.content });
    else if (m.role === 'tool') out.push({ role: 'tool', content: m.content, tool_call_id: m.toolCallId, name: m.name });
    else out.push({ role: 'assistant', content: m.content ?? '', ...(m.toolCalls?.length ? { tool_calls: m.toolCalls.map((c) => ({ id: c.id, type: 'function', function: { name: c.name, arguments: JSON.stringify(c.arguments ?? {}) } })) } : {}) });
  }
  return out;
}
const toolsWire = (tools: ToolDef[]) => tools.map((t) => ({ type: 'function', function: { name: t.name, description: t.description, parameters: t.parameters } }));

/** Reads `choices[0].message` (OpenAI shape) or the older Workers AI `{ response, tool_calls }`. Anything else is `bad_response`. */
export function readChatResult(raw: unknown): LlmResponse {
  if (!isObj(raw)) throw new LlmError('bad_response', false);
  let content: unknown;
  let rawCalls: unknown;
  if (Array.isArray(raw.choices)) {
    const msg = isObj(raw.choices[0]) ? (raw.choices[0] as Record<string, unknown>).message : undefined;
    if (!isObj(msg)) throw new LlmError('bad_response', false);
    content = msg.content;
    rawCalls = msg.tool_calls;
  } else if ('response' in raw || 'tool_calls' in raw) {
    content = raw.response;
    rawCalls = raw.tool_calls;
  } else throw new LlmError('bad_response', false);
  if (content != null && typeof content !== 'string') throw new LlmError('bad_response', false);
  if (rawCalls != null && !Array.isArray(rawCalls)) throw new LlmError('bad_response', false);
  const calls: ToolCall[] = (rawCalls ?? []).map((c, i) => {
    if (!isObj(c)) throw new LlmError('bad_response', false);
    const fn = isObj(c.function) ? c.function : c;
    if (typeof fn.name !== 'string' || !fn.name) throw new LlmError('bad_response', false);
    const name = safeToolName(fn.name);
    return { id: typeof c.id === 'string' && c.id ? c.id : `call_${i}`, name, arguments: parseArgs(fn.arguments) };
  });
  const text = typeof content === 'string' ? stripThinking(content) : '';
  const u = isObj(raw.usage) ? raw.usage : {};
  return {
    ...(text ? { text } : {}),
    ...(calls.length ? { toolCalls: calls } : {}),
    usage: { inputTokens: typeof u.prompt_tokens === 'number' ? u.prompt_tokens : 0, outputTokens: typeof u.completion_tokens === 'number' ? u.completion_tokens : 0 },
  };
}

/** The binding throws with the platform's text; classify without copying it. */
function classify(err: unknown): LlmError {
  const text = err instanceof Error ? err.message : '';
  if (/429|capacity|rate/i.test(text)) return new LlmError('rate_limited', true, 429);
  if (/timeout|timed out/i.test(text)) return new LlmError('timeout', true);
  return new LlmError('network', true);
}

/** What a reader may see of a reply that is still arriving: no think block, not even the first letters of its tag. */
function visibleSoFar(full: string): string {
  let s = full.replace(/<think>[\s\S]*?<\/think>/gi, '');
  const open = s.search(/<think>/i);
  if (open >= 0) s = s.slice(0, open);
  const lt = s.lastIndexOf('<');
  if (lt >= 0 && '<think>'.startsWith(s.slice(lt).toLowerCase())) s = s.slice(0, lt);
  return s.trimStart();
}

/** Server-sent events, in the OpenAI `choices[0].delta` shape or the older `{ response }` one. No end marker or nothing said = `bad_response`. */
export async function readChatStream(body: ReadableStream<Uint8Array>, onDelta: (text: string) => void): Promise<LlmResponse> {
  const decoder = new TextDecoder();
  const reader = body.getReader();
  const calls: Array<{ id?: string; name: string; arguments: unknown }> = [];
  let buffer = '';
  let full = '';
  let sent = 0;
  let ended = false;
  let inputTokens = 0;
  let outputTokens = 0;
  const event = (line: string): void => {
    if (!line.startsWith('data:')) return;
    const data = line.slice(5).trim();
    if (data === '[DONE]') { ended = true; return; }
    let j: unknown;
    try {
      j = JSON.parse(data);
    } catch {
      throw new LlmError('bad_response', false);
    }
    if (!isObj(j)) return;
    if (isObj(j.usage)) {
      if (typeof j.usage.prompt_tokens === 'number') inputTokens = Math.max(inputTokens, j.usage.prompt_tokens);
      if (typeof j.usage.completion_tokens === 'number') outputTokens = Math.max(outputTokens, j.usage.completion_tokens);
    }
    const choice = Array.isArray(j.choices) && isObj(j.choices[0]) ? (j.choices[0] as Record<string, unknown>) : undefined;
    if (choice?.finish_reason) ended = true;
    const delta = choice && isObj(choice.delta) ? choice.delta : undefined;
    const piece = delta ? delta.content : j.response;
    if (typeof piece === 'string') full += piece;
    const parts = delta ? delta.tool_calls : j.tool_calls;
    if (Array.isArray(parts)) {
      parts.forEach((part, k) => {
        if (!isObj(part)) return;
        const fn = isObj(part.function) ? part.function : part;
        const i = typeof part.index === 'number' ? part.index : calls.length + k;
        const call = (calls[i] ??= { name: '', arguments: '' });
        if (typeof part.id === 'string' && part.id) call.id = part.id;
        if (typeof fn.name === 'string' && fn.name) call.name = fn.name;
        if (typeof fn.arguments === 'string') call.arguments = `${typeof call.arguments === 'string' ? call.arguments : ''}${fn.arguments}`;
        else if (fn.arguments !== undefined) call.arguments = fn.arguments;
      });
    }
    const visible = visibleSoFar(full);
    if (visible.length > sent) {
      onDelta(visible.slice(sent));
      sent = visible.length;
    }
  };
  try {
    for (;;) {
      const { done, value } = await reader.read();
      buffer += done ? decoder.decode() : decoder.decode(value, { stream: true });
      const lines = buffer.split('\n');
      buffer = done ? '' : lines.pop()!;
      lines.forEach(event);
      if (done) break;
    }
  } catch (err) {
    void reader.cancel().catch(() => undefined);
    throw err instanceof LlmError ? err : classify(err);
  }
  if (!ended || (!full && !calls.length)) throw new LlmError('bad_response', false);
  const done = readChatResult({ choices: [{ message: { content: full, tool_calls: calls.filter(Boolean).map((c) => ({ ...(c.id ? { id: c.id } : {}), function: { name: c.name, arguments: c.arguments } })) } }] });
  return { ...done, usage: { inputTokens, outputTokens } };
}

export class WorkersAiProvider implements LlmProvider {
  readonly byoKey = false;
  /** `model` is a default; a request may carry its own (per-job routing). */
  private readonly ai: AiBinding;
  private readonly model: string;
  constructor(ai: AiBinding, model: string) {
    this.ai = ai;
    this.model = model;
  }
  private async run(req: LlmRequest, extra: Record<string, unknown>): Promise<unknown> {
    try {
      return await this.ai.run(req.model ?? this.model, { messages: toWire(req), ...(req.tools.length ? { tools: toolsWire(req.tools) } : {}), max_tokens: req.maxTokens, temperature: 0.3, ...extra });
    } catch (err) {
      throw classify(err);
    }
  }
  async complete(req: LlmRequest): Promise<LlmResponse> {
    return readChatResult(await this.run(req, {}));
  }
  /** The call goes through the same binding as `complete`, so a host that wraps the binding sees it. */
  async stream(req: LlmRequest, onDelta: (text: string) => void): Promise<LlmResponse> {
    const raw = await this.run(req, { stream: true });
    if (!(raw instanceof ReadableStream)) return readChatResult(raw); // a binding that answers at once
    return readChatStream(raw as ReadableStream<Uint8Array>, onDelta);
  }
}
