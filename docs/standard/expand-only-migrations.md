# Standard: migrations are expand-only (migrate, verify, deploy)

**Rule (D07-021, register Decision 8).** A migration inside a deploy only ADDS: new tables, new nullable or defaulted columns, new indexes. Nothing the previous Worker version reads or writes may disappear or change shape in the same deploy. Removals (drop, rename, type change, NOT NULL tightening) ship in a LATER deploy, in their own PR, labelled `destructive-migration`.

**Why.** A Worker rollback never undoes a D1 schema change. If the new code is bad, rollback restores the old code against the new schema; that only works when the new schema is a superset of the old. Expand-only is the rollback story.

**Order, always: migrate, verify, deploy.** Apply the migration to the live database first, check it (row counts, `PRAGMA table_info`, a read through the OLD code path), then deploy the Worker that uses it. Old Worker + new schema must work; that is the state during the gap and after a rollback.

**The two-deploy contract.** To replace a column: deploy 1 adds the new column, dual-writes both, moves readers to the new one, backfills; deploy 2 (a later PR, label `destructive-migration`) drops the old column once no running version reads it. Same for table rename and type change (add new, backfill, switch, drop later). A table rebuild (`CREATE x_new`, copy, `DROP x`, rename) is destructive: it takes the label.

**What the guard flags** (`ops/migration-guard.mjs`, new migration files only): `DROP TABLE`, `ALTER TABLE ... DROP`, `... RENAME` (table or column), `ALTER COLUMN ... TYPE`, `SET NOT NULL`/`SET DATA`, `TRUNCATE`, `DELETE FROM` with no `WHERE`, `ADD COLUMN ... NOT NULL` with no `DEFAULT`. It reads SQL with comments and string literals blanked. DO (SQLite) migrations written in TypeScript: add `--ext sql,ts` and keep the SQL in the migrations directory. Residual: the match is statement-shaped, so SQL assembled at runtime from fragments is not seen; keep migrations literal.

**The label.** CI exports the PR's labels as `PR_LABELS` (comma list or JSON array). Exact match on `destructive-migration` lets the guard pass and prints what it allowed; a PR with the label should say in its body which deploy removed the last reader.

**Consumer CI snippet** (vendored as `scripts/foundation/migration-guard.mjs`; needs full history for the merge base):
```yaml
  migration-guard:
    runs-on: ${{ fromJSON(vars.EBDA_RUNS_ON || '["ubuntu-latest"]') }}
    timeout-minutes: 5
    if: github.event_name == 'pull_request'
    steps:
      - uses: actions/checkout@<40-hex sha>
        with: { fetch-depth: 0 }
      - name: Expand-only migrations (D07-021)
        env:
          PR_LABELS: ${{ toJSON(github.event.pull_request.labels.*.name) }}
        run: node scripts/foundation/migration-guard.mjs --base origin/${{ github.base_ref }} --dir migrations
```
Add the job to the required checks. Local run: `PR_LABELS= node scripts/foundation/migration-guard.mjs --base origin/main`.

**Gate.** `test/migration-guard.test.ts`: every flagged form, the safe forms, exact-label matching (a near-miss label does not unlock), and git mode scanning only ADDED files.

sources: canon D07-021, register Decision 8.
