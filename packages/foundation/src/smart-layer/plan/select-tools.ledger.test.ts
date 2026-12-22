/**
 * The cost of a ranking change, case by case. Every question of two registry snapshots is asked, and the ones whose tool is NOT
 * in the offered 15 are listed by id. The list must match exactly: a change that loses a question fails here, and one that wins a
 * question back removes its line.
 * Chat: select-tools.chat.fixture.json (every tool, every example, the golden and red-team questions). Store: select-tools.fixture.json.
 */
import { describe, expect, it } from 'vitest';
import chat from './select-tools.chat.fixture.json';
import store from './select-tools.fixture.json';
import { selectTools } from './select-tools';
import type { RegistryCap, RegistryView, ToolSpec } from '../types';

interface Snapshot {
  caps: Array<{ id: string; status: string; policy: string; titleAr: string; titleEn: string; questions: string[] }>;
  tools: Array<{ name: string; capabilityId: string; description: string; policy: string }>;
  /** [id, needed tool, question, earlier turns] */
  asked?: Array<[string, string, string, string[]]>;
}

function ledger(s: Snapshot): { total: number; lost: string[] } {
  const caps = s.caps.map(
    (c): RegistryCap => ({
      id: c.id,
      version: 1,
      status: c.status as RegistryCap['status'],
      policy: c.policy as RegistryCap['policy'],
      undo: 'reversible',
      title: { ar: c.titleAr, en: c.titleEn },
      appPaths: [],
      uiLabels: { ar: [c.titleAr], en: [c.titleEn] },
      helpArticle: null,
      examples: c.questions,
      area: 'x',
    }),
  );
  const view: RegistryView = { caps: new Map(caps.map((c) => [c.id, c])), byAppPath: () => undefined };
  const tools = s.tools.map(
    (t): ToolSpec => ({
      name: t.name,
      capabilityId: t.capabilityId,
      description: t.description,
      args: { safeParse: (x: unknown) => ({ success: true as const, data: x }) },
      jsonSchema: { type: 'object' },
      policy: t.policy as ToolSpec['policy'],
      undo: 'reversible',
      resultTrust: 'store-data',
    }),
  );
  const cases: Array<[string, string[], string, string[]]> = (s.asked ?? []).map(([id, need, q, context]) => [id, [need], q, context]);
  // any tool of the capability answers its own example question
  for (const c of caps) {
    const own = s.tools.filter((t) => t.capabilityId === c.id).map((t) => t.name);
    if (c.status === 'live' && c.policy !== 'forbidden' && own.length) c.examples.forEach((q, i) => cases.push([`ex:${c.id}:${i + 1}`, own, q, []]));
  }
  const lost = cases
    .filter(([, need, q, context]) => !selectTools(q, tools, view, { mode: 'act', untrustedInContext: false, context }).some((t) => need.includes(t.name)))
    .map(([id]) => id);
  return { total: cases.length, lost: lost.sort() };
}

// hundreds of questions over the whole tool list, slower again under coverage: the 5 s default is not enough
const SLOW_MS = 120_000;

describe('selectTools ledger: which real questions do not get their tool', () => {
  it('Chat', () => {
    const out = ledger(chat as unknown as Snapshot);
    expect(out.total).toBe(625);
    expect(out.lost).toEqual([
      'conf-sendtext-en', // the title tie-break ranks «order» screens above send_text; the fix is its title in Chat
      'conf-sendtext-franco',
      'ex:offboarding.request:6',
    ]);
  }, SLOW_MS);
  it('Store', () => {
    const out = ledger(store as unknown as Snapshot);
    expect(out.total).toBeGreaterThan(100);
    expect(out.lost).toEqual([]);
  }, SLOW_MS);
});
