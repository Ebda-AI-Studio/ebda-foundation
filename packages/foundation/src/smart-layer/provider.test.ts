import { describe, expect, it } from 'vitest';
import { WorkersAiProvider, readChatResult, safeToolName } from './provider';

describe('WorkersAiProvider wire format', () => {
  it('sends an empty string, never null, as the content of a tool-calling assistant turn (Workers AI rejects null with HTTP 400)', async () => {
    let sent: { messages: { role: string; content: unknown }[] } | undefined;
    const ai = { run: async (_m: string, input: Record<string, unknown>) => { sent = input as typeof sent; return { response: 'ok' }; } };
    await new WorkersAiProvider(ai, 'm').complete({
      system: 's',
      messages: [
        { role: 'user', content: 'hi' },
        { role: 'assistant', content: '', toolCalls: [{ id: 'c1', name: 'f', arguments: {} }] },
        { role: 'tool', content: '{}', toolCallId: 'c1', name: 'f' },
      ],
      tools: [{ name: 'f', description: 'd', parameters: { type: 'object', properties: {} } }],
      maxTokens: 10,
    } as never);
    const assistant = sent!.messages.find((m) => m.role === 'assistant')!;
    expect(assistant.content).toBe('');
    expect(sent!.messages.every((m) => typeof m.content === 'string')).toBe(true);
  });
});

describe('a tool name from the model is untrusted text', () => {
  const SECRET = ['sk', 'live', '4eC39HqLyjWDarjtT1zdp7dc'].join('_'); // split: no contiguous secret-shaped literal in the source
  it('keeps a plain snake_case name and turns anything else into invalid_name', () => {
    expect(safeToolName('inventory_adjust')).toBe('inventory_adjust');
    for (const bad of [SECRET, 'ahmed@example.com', 'عباية', 'a'.repeat(65), 'Inventory_Adjust', '1tool', 'x y'])
      expect(safeToolName(bad)).toBe('invalid_name');
  });
  it('the parsed tool call carries the fixed name, never the secret-shaped one', () => {
    const r = readChatResult({ response: '', tool_calls: [{ id: 'c1', function: { name: SECRET, arguments: '{}' } }] });
    expect(r.toolCalls?.[0]?.name).toBe('invalid_name');
    expect(JSON.stringify(r)).not.toContain(SECRET);
  });
});
