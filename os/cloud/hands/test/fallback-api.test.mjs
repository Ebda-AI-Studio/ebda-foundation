// OS-FALLBACK-1 phase 2: the Mac API-key mode ('mac-api'). The daily dollar cap is REQUIRED (refuse to start without it), the guard is a dollar
// ledger instead of the weekly-usage reading, and the key never reaches a log line.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { authModeOf, billableKeyTripwire, expectedApiKeySource } from '../lib/auth.mjs';
import { DailyBudgetGuard } from '../lib/usage-guard.mjs';
import { runBatch } from '../lib/run.mjs';
import { main } from '../run-batch.mjs';

const KEY = 'sk-ant-SENTINEL-do-not-log-0123456789';
const ok = { ANTHROPIC_API_KEY: KEY, HANDS_DAILY_BUDGET_USD: '5', HANDS_API_SPEND_LIMIT_USD: '50' };
const dirs = [];
const tmp = async () => { const d = await mkdtemp(join(tmpdir(), 'fb-ledger-')); dirs.push(d); return d; };
afterEach(async () => { while (dirs.length) await rm(dirs.pop(), { recursive: true, force: true }); });

describe('mac-api tripwire', () => {
  it('mode is chosen only by HANDS_MAC_AUTH=api off the sandbox; login stays the default', () => {
    expect(authModeOf({ HANDS_MAC_AUTH: 'api' }, false)).toBe('mac-api');
    expect(authModeOf({}, false)).toBe('login');
    expect(authModeOf({ HANDS_MAC_AUTH: 'api' }, true)).toBe('api'); // the container ignores it
    expect(expectedApiKeySource('mac-api')).toBe('ANTHROPIC_API_KEY');
  });
  it('passes with key + daily budget + console limit', () => expect(billableKeyTripwire(ok, 'mac-api')).toBeNull());
  it('REFUSES without HANDS_DAILY_BUDGET_USD: unset, 0, negative, non-numeric', () => {
    for (const v of [undefined, '', '0', '-3', 'abc', 'NaN', 'Infinity']) {
      expect(billableKeyTripwire({ ...ok, HANDS_DAILY_BUDGET_USD: v }, 'mac-api'), String(v)).toMatch(/HANDS_DAILY_BUDGET_USD/);
    }
  });
  it('keeps the console limit as its own requirement, and refuses a missing key, an OAuth token and foreign endpoints', () => {
    expect(billableKeyTripwire({ ...ok, HANDS_API_SPEND_LIMIT_USD: undefined }, 'mac-api')).toMatch(/HANDS_API_SPEND_LIMIT_USD/);
    expect(billableKeyTripwire({ ...ok, ANTHROPIC_API_KEY: undefined }, 'mac-api')).toMatch(/needs ANTHROPIC_API_KEY/);
    expect(billableKeyTripwire({ ...ok, CLAUDE_CODE_OAUTH_TOKEN: 'o' }, 'mac-api')).toMatch(/two credentials/);
    expect(billableKeyTripwire({ ...ok, ANTHROPIC_BASE_URL: 'https://evil.example' }, 'mac-api')).toMatch(/foreign|billable/);
  });
  it('the login tripwire is unchanged: a key on the Mac without the api marker is still refused', () => {
    expect(billableKeyTripwire({ ANTHROPIC_API_KEY: KEY }, 'login')).toMatch(/must not hold ANTHROPIC_API_KEY/);
  });
});

describe('main() non-dry-run in mac-api mode (the path a dry run skips)', () => {
  const base = { HANDS_MAC_AUTH: 'api', HANDS_MAC_TOKEN: 'm', BRAIN_URL: 'http://127.0.0.1:9', HANDS_GIT_NAME: 'n', HANDS_GIT_EMAIL: 'e', ...ok };
  it('exits 4 without a daily budget and the key never appears in the output', async () => {
    const lines = [];
    expect(await main(['--claim'], { ...base, HANDS_DAILY_BUDGET_USD: undefined }, (s) => lines.push(s))).toBe(4);
    expect(lines.join('\n')).toMatch(/HANDS_DAILY_BUDGET_USD/);
    expect(lines.join('\n')).not.toContain(KEY);
  });
  it('exits 4 with a zero budget; with a valid configuration the key is still never logged', async () => {
    const lines = [];
    expect(await main(['--claim'], { ...base, HANDS_DAILY_BUDGET_USD: '0' }, (s) => lines.push(s))).toBe(4);
    await main(['--claim'], { ...base, HANDS_CONFIG_JSON: '{"repos":{}}', HANDS_WORKDIR: await tmp(), HANDS_SPEND_LEDGER_DIR: await tmp() }, (s) => lines.push(s));
    expect(lines.join('\n')).not.toContain(KEY);
  });
});

describe('DailyBudgetGuard', () => {
  const day1 = Date.parse('2026-12-01T10:00:00Z');
  it('refuses an invalid cap (fail closed)', async () => {
    for (const v of [undefined, 0, -1, Number.NaN, Infinity]) {
      expect((await new DailyBudgetGuard({ dailyUsd: v, ledgerDir: await tmp() }).check()).allowed, String(v)).toBe(false);
    }
  });
  it('allows under the cap, refuses at or over it, and a new UTC day starts at zero', async () => {
    let now = day1;
    const g = new DailyBudgetGuard({ dailyUsd: 5, ledgerDir: await tmp(), now: () => now });
    expect((await g.check()).allowed).toBe(true);
    g.record(2.5);
    expect(g.remainingUsd()).toBeCloseTo(2.5);
    g.record(2.5);
    expect((await g.check()).allowed).toBe(false);
    expect((await g.check()).reason).toMatch(/daily budget \$5\.00 spent/);
    now = Date.parse('2026-12-02T00:00:01Z');
    expect((await g.check()).allowed).toBe(true);
  });
  it('an unreadable ledger refuses (unknown spend is never zero)', async () => {
    const d = await tmp();
    const g = new DailyBudgetGuard({ dailyUsd: 5, ledgerDir: d, now: () => day1 });
    g.record(1);
    const bad = new DailyBudgetGuard({ dailyUsd: 5, ledgerDir: join(d, '2026-12-01.usd'), now: () => day1 }); // a file where the dir should be
    expect((await bad.check()).allowed).toBe(false);
  });
  it('runBatch: once the day is spent every job goes back to the queue (skipped_usage), none is run', async () => {
    const g = new DailyBudgetGuard({ dailyUsd: 1, ledgerDir: await tmp(), now: () => day1 });
    g.record(1);
    const outs = [];
    const brain = { outcome: async (id, o) => outs.push([id, o.status]), usage: async () => {} };
    const res = await runBatch({ runId: 'r', kind: 'nightly', perJobCapMin: 5, jobs: [{ id: 'j1', finding: { kind: 'pr-stuck', repo: 'o/r' } }, { id: 'j2', finding: { kind: 'pr-stuck', repo: 'o/r' } }] }, { brain, cfg: { runCapMin: 30 }, exec: async () => { throw new Error('must not run'); }, usage: g, env: {}, creds: {} });
    expect(res.map((r) => r.status)).toEqual(['skipped_usage', 'skipped_usage']);
    expect(outs).toHaveLength(2);
  });
});
