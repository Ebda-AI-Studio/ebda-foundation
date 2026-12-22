# Performance habits

Five habits that cost money or seconds. Each is checked by `ops/perf-habits-guard.mjs` (test: `test/perf-habits-guard.test.ts`).

| Rule id | Do | Do not |
|---|---|---|
| `spinner-for-loading` | Show a skeleton in the shape of the content that is loading. | A spinner in place of a page, list or card. A spinner inside a button that is saving is fine. |
| `search-without-cancel` | Cancel the older request (`AbortController`, or a query library that does). | Let an old search answer arrive after a newer one. |
| `offset-order-list` | Page order lists by cursor (the last id or time seen). | `OFFSET` / `skip`: every page reads all the rows before it. |
| `unused-package` | Remove a runtime dependency when its last use goes. | Keep a dependency nothing names. |
| `unshared-stale-refresh` | One background refresh per key; requests that arrive meanwhile share it. | Every request on a stale entry starting its own refresh. |

## How a product adopts it

1. Once: `node perf-habits-guard.mjs --init`, and commit `perf-habits.baseline.json`.
2. CI: `node perf-habits-guard.mjs` in a required job.
3. After fixing cases: `node perf-habits-guard.mjs --lower`.

The baseline only goes down. Raising a number or adding an entry by hand loosens the check: that is the owner's decision.

## What it does not see

The checks read text, not the program. A habit written another way passes, so review still looks for them.
