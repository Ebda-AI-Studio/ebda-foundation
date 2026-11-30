# Standard: tenant isolation on D1 / Durable Objects is by construction

**Rule (D09-033, register Decision 10).** Every tenant table carries `store_id` (the consumer may choose another key, one per repo). ALL SQL for tenant data lives in ONE query layer that injects the scope; nothing outside it calls `prepare(` / `sql.exec(` / sql tags. Resolvers throw or 404 on an unresolved store id, never default to the first store. Extend the same scope to DO ids, R2 keys, Queue messages, caches and search indexes (key prefix `store/<id>/`).

**Residual (record it as a Ruling in the consumer).** D1 has no row-level security. Postgres RLS fails closed when the claim is missing; here a forgotten `WHERE store_id = ?` leaks silently. The weakness is real and by construction; the three checks below are what replaces the database's enforcement.

**Three checks, shipped as vendored ops files:**
1. `ops/tenant-isolation.mjs lint` flags raw SQL outside `layerDirs` (test files are not scanned; a single line opts out with `// tenant-lint-ignore: <reason>`, a bare marker still fails; cross-tenant sweeps such as a cron are the legitimate use and each is a Ruling).
2. `ops/tenant-isolation.mjs coverage` reads the migrations: every `CREATE TABLE` must carry the tenant key unless it is in `exemptTables` (global by design, e.g. `stores`), and no source file outside the layer may name a tenant table after FROM / JOIN / INTO / UPDATE.
3. `ops/two-store.mjs`, the two-store test: `assertTenantIsolation` creates store A and B, seeds both, reads through the layer as A and as B and fails if any row of the other appears or if the read is empty (a vacuous pass); `assertUnresolvedStoreThrows` fails if a missing or unknown id returns anything.

**Config** `tenant-isolation.config.json` at the consumer root (`layerDirs` is required, there is no safe default):
```json
{ "layerDirs": ["src/db"], "sourceDirs": ["src"], "migrationDirs": ["migrations"], "tenantKey": "store_id", "exemptTables": ["stores", "d1_migrations"] }
```
CI: `node scripts/foundation/tenant-isolation.mjs lint && node scripts/foundation/tenant-isolation.mjs coverage`. Both exit 1 with `file:line` on a finding.

**Two-store test template** (one per query-layer module that reads tenant data):
```ts
import { assertTenantIsolation, assertUnresolvedStoreThrows } from '../../scripts/foundation/two-store.mjs';
it('orders: store A never sees store B', async () => {
  await assertTenantIsolation({
    createStore: (label) => fixtures.createStore(`two-store-${label}`),   // a real store row
    seed: (storeId) => fixtures.createOrder(storeId),
    read: (storeId) => orders.list({ storeId }),                           // THROUGH THE LAYER
    ownerOf: (row) => row.storeId,
  });
});
it('orders: an unresolved store throws', () => assertUnresolvedStoreThrows((id) => orders.list({ storeId: id })));
```
**Mutation note (mandatory, once per test).** Remove the scope from the layer function (delete the `store_id = ?` injection) and run the test: it MUST go red. If it stays green the test is not proving the scope; fix the test before trusting it. Put the red output in the PR.

**Gate.** `test/tenant-isolation.test.ts` carries the mutation for each check (shrunk `layerDirs`, a table without the key, a route naming a tenant table, an unscoped layer, a default-to-first resolver).

sources: canon D09-033, register Decision 10.
