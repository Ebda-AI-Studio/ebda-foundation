import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { changesRows, untestedDataSteps } from '../ops/backfill-test-guard.mjs';

const files: Record<string, string> = {
  'migrations/0007_pause.sql': "ALTER TABLE s ADD COLUMN paused_by TEXT;\nUPDATE s SET paused_by = 'us' WHERE paused = 1;",
  'migrations/0008_table.sql': "-- UPDATE nothing\nCREATE TABLE t (id TEXT);\nINSERT INTO t (id) VALUES ('UPDATE x');",
  'scripts/backfill-slugs.mjs': 'export {}',
  'test/pause.test.ts': '// EXISTING-ROWS: 0007_pause\n',
};
const read = (f: string) => files[f] ?? '';
const added = (...names: string[]) => names.map((file) => ({ status: 'A', file }));

describe('backfill-test-guard (LEARN-1222)', () => {
  it('tells a data step from a schema change or a seed', () => {
    expect(changesRows(read('migrations/0007_pause.sql'), 'a.sql')).toBe(true);
    expect(changesRows(read('migrations/0008_table.sql'), 'a.sql')).toBe(false);
    expect(changesRows('INSERT OR IGNORE INTO a (x) SELECT y FROM b;', 'a.sql')).toBe(true);
    expect(changesRows('await db.exec("DELETE FROM sessions WHERE old = 1")', 'migrations/1.ts')).toBe(true);
    expect(changesRows('CREATE TRIGGER t AFTER INSERT ON a BEGIN UPDATE b SET x = 1; END;', 'a.sql')).toBe(false);
    expect(changesRows('CREATE TRIGGER t AFTER INSERT ON a BEGIN UPDATE b SET x = 1; DELETE FROM c; END;', 'a.sql')).toBe(false);
  });
  it('does not warn about itself', () => {
    expect(untestedDataSteps(added('ops/backfill-test-guard.mjs', 'scripts/foundation/backfill-test-guard.mjs'), read)).toEqual([]);
  });
  it('warns for a data step and a backfill that no test names', () => {
    expect(untestedDataSteps(added('migrations/0007_pause.sql', 'migrations/0008_table.sql', 'scripts/backfill-slugs.mjs'), read)).toEqual([
      'migrations/0007_pause.sql',
      'scripts/backfill-slugs.mjs',
    ]);
  });
  it('a test in the same branch that names the step clears it; a deleted test does not', () => {
    expect(untestedDataSteps(added('migrations/0007_pause.sql', 'test/pause.test.ts'), read)).toEqual([]);
    expect(untestedDataSteps([...added('migrations/0007_pause.sql'), { status: 'D', file: 'test/pause.test.ts' }], read)).toHaveLength(1);
  });
});
