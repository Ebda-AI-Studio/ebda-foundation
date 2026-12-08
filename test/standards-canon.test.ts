import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const read = (f: string) => readFileSync(`os/standard/${f}.md`, 'utf8');

// Each case fails if the contradicting pre-canon text returns (canon CANON-FOCUS-1; audit matrix s3 #5/#14/#15/#17/#22, s4 #2-#4).
describe('canon-aligned standards', () => {
  it('refund-bound-in-schema: M13 record-in-full, never a CHECK that aborts', () => {
    const s = read('refund-bound-in-schema');
    expect(s).toMatch(/M13/);
    expect(s).toMatch(/Do NOT add `CHECK/);
    expect(s).toMatch(/P1 alert/);
    expect(s).toMatch(/reconcile/i);
    expect(s).not.toMatch(/must refuse refunded > charged/);
    expect(s).not.toMatch(/^CHECK \(refunded_amount <= amount\) or a trigger\./m);
  });
  it('touch-target-24: floor is 44 px, 48 px on merchant flows', () => {
    const s = read('touch-target-24');
    expect(s).toMatch(/44 px everywhere/);
    expect(s).toMatch(/48 px/);
    expect(s).not.toMatch(/must be at least 24x24/);
    expect(s).not.toMatch(/Use h-6 w-6 or larger/);
  });
  it('migration-deploy-no-approval: label only for money, auth, destructive migrations, infra deletes', () => {
    const s = read('migration-deploy-no-approval');
    expect(s).toMatch(/money, auth, destructive migrations and infra deletes/);
    expect(s).not.toMatch(/put a manual approval step in front of migrations/);
    expect(s).not.toMatch(/Run migrations in a job with `environment: production` and required reviewers/);
  });
  it('backup-offsite-copy: Decision 9, same Cloudflare account, no second provider', () => {
    const s = read('backup-offsite-copy');
    expect(s).toMatch(/Decision 9/);
    expect(s).toMatch(/Time Travel/);
    expect(s).toMatch(/Do NOT add a second account/);
    expect(s).toMatch(/ITEM FOR AHMAD/);
    expect(s).not.toMatch(/off the machine and off the account/);
    expect(s).not.toMatch(/R2\/S3 in another account/);
  });
  it.each(['cf-hyperdrive-pool', 'rls', 'rls-proof-nightly-red'])('%s is marked stale-for-D1', (f) => {
    expect(read(f).startsWith('> STALE FOR D1')).toBe(true);
  });
});

describe('this repo points to the canon', () => {
  it('CLAUDE.md names the canon and the decisions, under the 16 KB cap, without a personal path', () => {
    const s = readFileSync('CLAUDE.md', 'utf8');
    expect(s).toContain('EBDA-CANON.md');
    expect(s).toContain('DECISIONS.md');
    expect(Buffer.byteLength(s)).toBeLessThan(16_384);
    expect(s).not.toMatch(/\/Users\/|~\/Desktop/);
  });
});

// The dated audit lens snapshot and the index must not carry the pre-canon text either.
describe('lens snapshot and index follow the canon', () => {
  const lens = readFileSync('os/audit/lenses/ebda-2026-10.md', 'utf8');
  const index = readFileSync('os/standard/00-index.md', 'utf8');
  it('lens snapshot: old fix text is gone, superseded markers are present', () => {
    for (const old of ['Fix: CHECK (refunded_amount <= amount) or a trigger.', 'second provider (R2/S3 in another account)', 'Run migrations in a job with `environment: production` and required reviewers', 'at least 24x24 CSS px', 'Use h-6 w-6 or larger', 'off the machine and off the account', 'put a manual approval step in front of migrations'])
      expect(lens, old).not.toContain(old);
    for (const m of ['M13', 'Decision 9', 'Decision 7', 'Decision 40']) expect(lens, m).toContain(`SUPERSEDED by ${m === 'M13' ? 'canon M13' : m}`);
  });
  it('index rows carry the canon wording and the stale marks', () => {
    const row = (slug: string) => index.split('\n').find((l) => l.includes(`\`${slug}\``)) ?? '';
    expect(row('refund-bound-in-schema')).toMatch(/M13/);
    expect(row('touch-target-24')).toMatch(/44px/);
    expect(row('backup-offsite-copy')).toMatch(/Decision 9/);
    expect(row('migration-deploy-no-approval')).toMatch(/Decision 7/);
    for (const s of ['rls', 'rls-proof-nightly-red', 'cf-hyperdrive-pool']) expect(row(s), s).toMatch(/STALE FOR D1/);
    expect(row('touch-target-24')).not.toMatch(/24px\./);
  });
});
