# Standard: Worker startup and request cost

**Rule (LAZY-LOAD-COST-STANDARD-1221, binding for every Ebda product; constitution rules 2 and 15).** The bill risk comes from request work and from D1 and Durable Object calls, and a slow Worker start taxes every request. So: (1) a Worker's global scope loads only what every request needs, and rarely used routes and libraries load on demand; (2) every request class has a cost budget that is measured in production, rolled up into a cost per 100 stores per month, with alerts. This standard lands in ebda-foundation first; products consume the scripts and follow the rule from now on.

Related rulings: STARTUP-REAL-NUMBER-1221 (the startup number is Cloudflare's own, warn 400 ms, fail 600 ms), COST-BOUNDED and PLAN-CAPS-1216 (the Cloudflare bill stays bounded; every per-store cost driver has a cap).

## 1. Load on demand: what the global scope may hold

The code that runs when a Worker starts (the module's top level and everything it imports statically) runs again on every cold isolate, and a cold isolate is paid for by the request that meets it. So the global scope holds only what **every** request needs: the router, the auth and tenant-scope middleware, logging, the error handler.

Everything else loads when a request needs it, with a dynamic import inside the route or job:

```ts
router.post('/stores/:storeId/export', async (req, res) => {
  const { buildWorkbook } = await import('../lib/export/workbook'); // loaded on the first export, not at start
  ...
});
```

- A **static** `import` of a heavy module from the Worker entry (directly or through any chain of files) is a violation. A `import()` is the allowed way. `import type` is erased and does not count.
- Typical candidates: PDF and spreadsheet builders, zip and archive code, large vendor SDKs, timezone tables, anything used by a few routes or by an admin screen opened once a week, and any route of a feature most stores never switch on.
- A module that every request really needs is exempted in the product's config with a reason (see the enforcer).

## 2. The startup budget is Cloudflare's real number

The deploy prints `Worker Startup Time: N ms` (`wrangler deploy` and `wrangler versions upload`). That number, not a local guess, is the budget input:

| Startup time | Result |
|---|---|
| under 400 ms | ok |
| 400 ms to under 600 ms | warning (annotation and job-summary line) |
| 600 ms or more | the deploy job fails |
| no number in the deploy output | fails: zero is never green (an app with no Worker passes `--allow-missing`) |

Every product records its number per deploy: the check writes one line to the job summary (`Worker startup api: 288 ms ... -> ok`), and the product keeps the latest number per Worker in its register or status page. A relative gate on pull requests (the number against main's) stays in the product; this standard owns the absolute thresholds. Aim: under 200 ms for the API Worker.

## 3. Per-request cost: budget, measure, roll up

Request work, not idle time, is what is billed. Each **request class** gets a budget for four numbers:

| Number | What it counts |
|---|---|
| CPU ms | CPU time of the request (not wall time) |
| D1 rows read | rows scanned by the request's queries |
| D1 rows written | rows written, index writes included |
| DO calls | calls into Durable Objects (store DO, auth state, rate limiters) |

Request classes (each product names its own; start from these): storefront read (catalogue, product, layout), storefront cart and checkout, admin read, admin write, webhook intake, cron and queue job, assistant turn.

**Measure it in production**, sampled, in one Analytics Engine dataset keyed by the route **template** (never the raw path, never an id, no personal data). The Store's `apps/api/src/lib/request-budget.ts` is the model: one data point per sampled request (1 in 20; always for a non-2xx/3xx response and for a slow one), index = route template, blobs = store shard (id hashed into 64 buckets), method, status class, doubles = weight, wall ms and status. Add the four numbers above as further doubles (CPU ms, D1 rows read, D1 rows written, DO calls) when the product's data layer can report them: where it cannot yet, the standard says so in the product's register row rather than inventing a number.

**Alert** from the same dataset, like the Store's `request-budget-alert.ts`: an hourly job, ONE alert per breaching route, deduplicated per incident (a route is not paged again until it was seen healthy), a quiet route never pages (minimum request count), a missing token means skipped and reported, never an error. A route breaches when its p95 or error rate is over budget, or (once the counters exist) when its CPU, rows or DO calls per request pass the class budget.

**Roll up to money.** Per product, monthly:

```
cost per 100 stores per month =
  100 / activeStores * ( requests * (cpuMsPerRequest * cpuPrice)
                       + rowsRead * readPrice + rowsWritten * writePrice
                       + doCalls * doPrice )
```

Prices are the Cloudflare plan's published unit prices at the time of the calculation, kept in ONE config the roll-up reads, never typed into a doc. The roll-up sits next to the plan caps (PLAN-CAPS-1216): an alert fires when the estimate for 100 stores passes the cap the cost ruling set, and every per-store cost driver (a store's rows, DO calls, AI calls) has its own cap so one store cannot move the bill.

## 4. Enforcers (constitution rule 2)

| Part | Enforcer | State |
|---|---|---|
| 1. No heavy module in the Worker's global scope | `ops/worker-heavy-imports-guard.mjs` (+ `ops/worker-heavy-imports.default.json`, the heavy list), test `test/worker-heavy-imports-guard.test.ts` | enforced once a product vendors it and lists its Worker entries |
| 2. Real startup number, warn 400 / fail 600 | `ops/worker-startup-check.mjs`, test `test/worker-startup-check.test.ts` | enforced once a product's deploy job pipes its output through it |
| 3. Per-class cost budget, production measurement, alert | the product's request-budget counters and hourly alert (the Store's `request-budget.ts` and `request-budget-alert.ts`) | partial: latency and error rate are measured and alerted; D1 rows and DO calls per request are counted by the Store; CPU ms and Durable Object SQLite rows are not counted yet |
| 3. Cost per 100 stores per month | the product's roll-up job against the plan caps (COST-BOUNDED, PLAN-CAPS-1216) | the Store builds it (daily roll-up, marginal bill after the included allowances, cap per 100 stores); Durable Object duration (GB-s, $12.50 per million, 128 MB billed per active object) is not counted until a product wires a source, and a duration alert at 80% of the included 400,000 GB-s a month waits for it |

### Using the scripts in a product

Both scripts are vendored with the other ops files (`sync --ops <dir>`, listed in `lib/foundation.mjs` `OPS_FILES`), so the product runs them from its own vendored copy and never from a hand copy of the parser.

- **Startup**: in the deploy job, keep the deploy output and check it:
  `wrangler deploy 2>&1 | tee deploy.log` then `node <ops-dir>/worker-startup-check.mjs --app api --file deploy.log` (one step per Worker; `--warn` and `--fail` default to 400 and 600).
- **Heavy imports**: add `worker-heavy-imports.config.json` at the repo root and run `node <ops-dir>/worker-heavy-imports-guard.mjs --root .` in CI (or from a product test):

```json
{
  "entries": ["apps/api/src/worker.ts"],
  "aliases": { "@api/": "apps/api/src/" },
  "heavy": [{ "file": "apps/api/src/lib/pdf/**", "why": "PDF renderer: load on demand" }],
  "allow": [{ "module": "jszip", "reason": "every request needs it" }]
}
```

The default heavy list (`worker-heavy-imports.default.json`) always applies; a product adds modules or files under `heavy` and exempts one under `allow` with a reason. Zero entries, or an entry file that does not exist, fails.

**Residual.** The heavy guard follows static imports it can read (relative paths, the configured aliases, `index` files); a module reached through a dynamic string or a build-time alias it does not know is not followed, so the real startup number stays the final check. The startup number is measured at deploy, so a regression is caught on the deploy that introduced it, not on the pull request: the product's relative PR gate covers that.

sources: LAZY-LOAD-COST-STANDARD-1221, STARTUP-REAL-NUMBER-1221, COST-BOUNDED, PLAN-CAPS-1216, constitution rules 2 and 15.
