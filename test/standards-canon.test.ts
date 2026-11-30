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
