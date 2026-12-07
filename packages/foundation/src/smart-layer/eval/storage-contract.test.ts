import { describe, expect, it } from 'vitest';
import { memoryStorage } from './memory-storage';
import { runSmartLayerStorageContract } from './storage-contract';
import type { SmartLayerStorage, TurnRow } from '../types';

// The reference in-memory storage must satisfy the contract every real adapter is held to.
runSmartLayerStorageContract(() => memoryStorage(), { describe, it, expect });

// The contract must FAIL for a storage that loses the safety record, or reads "no record" as clean.
type Case = [string, () => Promise<void> | void];
async function failing(make: () => SmartLayerStorage): Promise<string[]> {
  const cases: Case[] = [];
  runSmartLayerStorageContract(make, { describe: (_n, fn) => fn(), it: (n, fn) => { cases.push([n, fn]); }, expect });
  const out: string[] = [];
  for (const [n, fn] of cases) {
    try { await fn(); } catch { out.push(n); }
  }
  return out;
}
const wrap = (fix: (t: TurnRow) => TurnRow): (() => SmartLayerStorage) => () => {
  const s = memoryStorage();
  return { ...s, loadTurns: async (a: string, b: string, c: number) => (await s.loadTurns(a, b, c)).map(fix) } as SmartLayerStorage;
};
describe('the storage contract catches a lossy turn store', () => {
  it('passes the reference storage', async () => expect(await failing(() => memoryStorage())).toEqual([]));
  it('fails a storage that drops the fields', async () => {
    expect((await failing(wrap(({ untrusted: _u, toolsOffered: _t, ...r }) => r as TurnRow))).length).toBeGreaterThan(0);
  });
  it('fails a storage that reads a missing record as clean (default 0, or !!value)', async () => {
    expect((await failing(wrap((t) => ({ ...t, untrusted: !!t.untrusted })))).length).toBeGreaterThan(0);
  });
  it('fails a storage that reads a missing record as null', async () => {
    expect((await failing(wrap((t) => ({ ...t, untrusted: t.untrusted ?? (null as unknown as undefined) })))).length).toBeGreaterThan(0);
  });
});
