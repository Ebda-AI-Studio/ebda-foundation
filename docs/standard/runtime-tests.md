# Standard: money and tenant tests run on the production runtime (workerd + D1)

**Rule (canon M11, constitution 24; D01-009, D01-016).** A test that proves a money or tenant rule runs on the production runtime: `@cloudflare/vitest-pool-workers` (workerd) with a real D1 binding. A node, pglite or sqlite look-alike can be green while production is red (different SQL dialect edges, no Durable Object semantics, different limits), so it is not evidence.

**Tag convention (keep it simple).** A test file is a money/tenant test when EITHER its name ends `.money.test.ts`, `.tenant.test.ts` or `.two-store.test.ts`, OR it carries a line comment `// @runtime: workers`. The tag is the author's claim; the guard enforces what the claim implies.

**Surface declaration.** `runtime-tests.config.json` at the repo root, `{ "surfaces": ["money", "tenant"] }`, or simply a `tenant-isolation.config.json` (see tenant-isolation.md). A repo that declares a surface and has ZERO tagged tests fails: zero is never green.

**What the guard fails on** (`ops/runtime-tests-guard.mjs --root <repo>`, exit 1 with `file: why`):
1. a tagged test not included by a workers-pool vitest config (a `vitest*.config.*` / `vitest.workspace.*` file naming `@cloudflare/vitest-pool-workers`; its `include` / `exclude` globs decide coverage; keep that config a dedicated file, a mixed node+workers file is not understood);
2. tagged tests exist but no workers-pool config exists at all;
3. a tagged test imports a look-alike (`@electric-sql/pglite`, `better-sqlite3`, `node:sqlite`, `sqlite3`, `sql.js`, `@libsql/client`, `libsql`) or pins `// @vitest-environment node|jsdom|happy-dom`;
4. a declared surface with zero tagged tests.

**CI.** Vendored with the other ops files (`--ops scripts/foundation`): `node scripts/foundation/runtime-tests-guard.mjs`. The foundation itself proves the guard in `test/runtime-tests-guard.test.ts` (compliant fixture passes, each violation fails, and mutants with the pool check or look-alike check removed are shown to let the violation through).

**Residual.** The guard checks configuration and imports, not that the workers pool actually booted: pair it with the deploy-verify and CI run itself (a workers project that never runs is caught by the zero rule only when it has no tagged tests at all).

sources: canon M11, D01-009, D01-016, constitution rule 24.
