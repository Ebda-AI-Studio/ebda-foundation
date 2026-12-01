// OS-FALLBACK-1 phase 2 + OS-FALLBACK-2: the Mac API-key mode ('mac-api'). NO daily dollar cap (waste guards instead, test/waste-guard.test.mjs); spend is
// recorded in a ledger, the Console limit marker stays required, and the key never reaches a log line.
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { authModeOf, billableKeyTripwire, expectedApiKeySource } from '../lib/auth.mjs';
import { SpendLedgerGuard } from '../lib/usage-guard.mjs';
import { runBatch } from '../lib/run.mjs';
import { main } from '../run-batch.mjs';

const KEY = 'sk-ant-SENTINEL-do-not-log-0123456789';
const ok = { ANTHROPIC_API_KEY: KEY, HANDS_API_SPEND_LIMIT_USD: '50' };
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
  it('passes with key + console limit and NO daily dollar cap', () => {
    expect(billableKeyTripwire(ok, 'mac-api')).toBeNull();
    expect(billableKeyTripwire({ ...ok, HANDS_DAILY_BUDGET_USD: '0' }, 'mac-api')).toBeNull(); // a stale cap variable neither required nor read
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
  it('exits 4 without the Console limit marker and the key never appears in the output; with a valid configuration the key is still never logged', async () => {
    const lines = [];
    expect(await main(['--claim'], { ...base, HANDS_API_SPEND_LIMIT_USD: undefined }, (s) => lines.push(s))).toBe(4);
    expect(lines.join('\n')).toMatch(/HANDS_API_SPEND_LIMIT_USD/);
    await main(['--claim'], { ...base, HANDS_CONFIG_JSON: '{"repos":{}}', HANDS_WORKDIR: await tmp(), HANDS_SPEND_LEDGER_DIR: await tmp() }, (s) => lines.push(s));
    expect(lines.join('\n')).not.toContain(KEY);
  });
  it('does not refuse for a missing daily budget any more', async () => {
    const lines = [];
    await main(['--claim'], { ...base, HANDS_DAILY_BUDGET_USD: undefined, HANDS_CONFIG_JSON: '{"repos":{}}', HANDS_WORKDIR: await tmp(), HANDS_SPEND_LEDGER_DIR: await tmp() }, (s) => lines.push(s));
    expect(lines.join('\n')).not.toMatch(/HANDS_DAILY_BUDGET_USD/);
  });
});

describe('SpendLedgerGuard (records and reports, never refuses)', () => {
  const day1 = Date.parse('2026-12-01T10:00:00Z');
  it('has no cap: any amount of spend still allows the next job, and a new UTC day starts at zero', async () => {
    let now = day1;
    const g = new SpendLedgerGuard({ ledgerDir: await tmp(), now: () => now });
    g.record(2.5);
    g.record(500);
    expect(g.spentUsd()).toBeCloseTo(502.5);
    const c = await g.check();
    expect(c.allowed).toBe(true);
    expect(c.reason).toMatch(/\$502\.50 spent today/);
    now = Date.parse('2026-12-02T00:00:01Z');
    expect(g.spentUsd()).toBe(0);
  });
  it('an unreadable ledger is reported as unknown, not zero, and does not stop work', async () => {
    const d = await tmp();
    new SpendLedgerGuard({ ledgerDir: d, now: () => day1 }).record(1);
    const bad = new SpendLedgerGuard({ ledgerDir: join(d, '2026-12-01.usd'), now: () => day1 }); // a file where the dir should be
    expect(Number.isNaN(bad.spentUsd())).toBe(true);
    const c = await bad.check();
    expect(c.allowed).toBe(true);
    expect(c.reason).toMatch(/unknown/);
  });
  it('runBatch: with a ledger guard (no remainingUsd) every job runs and gets the per-job ceiling, never a day remainder', async () => {
    const g = new SpendLedgerGuard({ ledgerDir: await tmp(), now: () => day1 });
    g.record(1000);
    const seen = [];
    const brain = { outcome: async () => {}, usage: async () => {}, leases: async () => ({ leases: [] }) };
    const exec = async (cmd, args) => { seen.push(cmd); return { code: 1, stdout: '', stderr: 'x', timedOut: false }; };
    const res = await runBatch({ runId: 'r', kind: 'nightly', perJobCapMin: 5, jobs: [{ id: 'j1', finding: { kind: 'pr-stuck', repo: 'o/r' } }, { id: 'j2', finding: { kind: 'pr-stuck', repo: 'o/r' } }] }, { brain, cfg: { jobBudgetUsd: 5, jobCapMin: 5, runCapMin: 30, repos: {} }, exec, usage: g, env: {}, creds: {} });
    expect(res).toHaveLength(2);
    expect(res.every((r) => r.status !== 'skipped_usage')).toBe(true);
  });
});
