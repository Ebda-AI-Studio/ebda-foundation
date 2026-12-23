import { describe, expect, it } from 'vitest';
import { CF_PRICES, CF_PRICES_CHECKED, overageUsd, planStorageCostUsd } from './cf-cost';

// The Store's public plans as published on 2026-12-22 (ebda-store packages/shared/src/schemas/plan-limits.ts: LOCKED_PUBLIC_PLANS,
// PLAN_CAPS, migration 0026). A copy: the Store's own test must feed the same function from those constants once it vendors this file.
const PLANS = [
  { code: 'basic', priceEgp: 1490, maxStorageMb: 2048, storageUsd: 0.037 },
  { code: 'growth', priceEgp: 3490, maxStorageMb: 20480, storageUsd: 0.37 },
  { code: 'business', priceEgp: 9990, maxStorageMb: 102400, storageUsd: 1.85 },
];
// COST-METER-RULES-1222: a deliberately weak pound, and the most of a plan's price its capped storage may cost.
const EGP_PER_USD = 100;
const MAX_STORAGE_SHARE = 0.05;

describe('cost per plan', () => {
  for (const p of PLANS) {
    it(`${p.code}: storage at the cap costs a small share of the price`, () => {
      const usd = planStorageCostUsd(p.maxStorageMb)!;
      expect(usd).toBeCloseTo(p.storageUsd, 3);
      expect(usd / (p.priceEgp / EGP_PER_USD)).toBeLessThanOrEqual(MAX_STORAGE_SHARE);
    });
  }
  it('a plan with no storage cap has no ceiling, never a cost of 0', () => {
    expect(planStorageCostUsd(null)).toBeNull();
  });
});

describe('price table', () => {
  it('every price has a source page and is positive', () => {
    expect(CF_PRICES_CHECKED).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    for (const [name, p] of Object.entries(CF_PRICES)) {
      expect(p.source, name).toMatch(/^https:\/\/developers\.cloudflare\.com\//);
      expect(p.usd, name).toBeGreaterThan(0);
      expect(p.per, name).toBeGreaterThan(0);
    }
  });
  it('charges only above the included amount', () => {
    expect(overageUsd('workerRequests', 10_000_000)).toBe(0);
    expect(overageUsd('workerRequests', 12_000_000)).toBeCloseTo(0.6, 9);
  });
});
