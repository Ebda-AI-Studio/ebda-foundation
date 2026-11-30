import { describe, expect, it } from 'vitest';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { hasLabel, scanSql } from '../ops/migration-guard.mjs';

const CLI = resolve(__dirname, '../ops/migration-guard.mjs');
const why = (sql: string) => scanSql(sql).map((x: { why: string }) => x.why);

describe('migration-guard scanSql', () => {
  it('accepts expand-only SQL', () => {
    for (const s of [
      'CREATE TABLE orders (id TEXT PRIMARY KEY, store_id TEXT NOT NULL);',
      'ALTER TABLE orders ADD COLUMN note TEXT;',
      "ALTER TABLE orders ADD COLUMN status TEXT NOT NULL DEFAULT 'new';",
      'CREATE INDEX idx_o ON orders(store_id);',
      'DELETE FROM sessions WHERE expires_at < 5;',
      "INSERT INTO t(a) VALUES ('DROP TABLE x; DELETE FROM y');",
      '-- DROP TABLE commented\n/* ALTER TABLE a DROP COLUMN b; */ SELECT 1;',
    ]) expect(why(s)).toEqual([]);
  });
  it.each([
    ['DROP TABLE orders;', /DROP TABLE/],
    ['drop table if exists orders', /DROP TABLE/],
    ['ALTER TABLE orders DROP COLUMN note;', /DROP removes/],
    ['ALTER TABLE "orders" DROP note;', /DROP removes/],
    ['ALTER TABLE orders RENAME TO orders2;', /RENAME/],
    ['ALTER TABLE orders RENAME COLUMN a TO b;', /RENAME/],
    ['ALTER TABLE orders ALTER COLUMN total TYPE bigint;', /type change/],
    ['ALTER TABLE orders ALTER COLUMN total SET DATA TYPE bigint;', /type change/],
    ['ALTER TABLE orders ALTER COLUMN note SET NOT NULL;', /tightening/],
    ['DELETE FROM orders;', /without WHERE/],
    ['TRUNCATE orders;', /TRUNCATE/],
    ['ALTER TABLE orders ADD COLUMN status TEXT NOT NULL;', /without DEFAULT/],
    ['ALTER TABLE orders ADD note TEXT NOT NULL;', /without DEFAULT/],
  ])('flags %s', (sql, re) => expect(why(sql).join('|')).toMatch(re));
  it('reports the line of the offending statement and finds it among safe ones', () => {
    const r = scanSql('CREATE TABLE a(x);\n\nALTER TABLE a ADD COLUMN y TEXT;\nDROP TABLE a;');
    expect(r).toHaveLength(1);
    expect(r[0].line).toBe(4);
  });
});

describe('migration-guard label', () => {
  it('matches the label exactly in a comma list or a JSON array of strings/objects', () => {
    expect(hasLabel('bug,destructive-migration')).toBe(true);
    expect(hasLabel('["a","Destructive-Migration"]')).toBe(true);
    expect(hasLabel('[{"name":"destructive-migration"}]')).toBe(true);
    expect(hasLabel('not-destructive-migration-really')).toBe(false);
    expect(hasLabel('')).toBe(false);
    expect(hasLabel(undefined)).toBe(false);
  });
});

describe('migration-guard CLI', () => {
  const dir = mkdtempSync(join(tmpdir(), 'mg-'));
  const bad = join(dir, 'bad.sql');
  const ok = join(dir, 'ok.sql');
  writeFileSync(bad, 'ALTER TABLE a DROP COLUMN b;');
  writeFileSync(ok, 'ALTER TABLE a ADD COLUMN b TEXT;');
  const run = (args: string[], labels?: string) => spawnSync('node', [CLI, ...args], { encoding: 'utf8', env: { ...process.env, PR_LABELS: labels ?? '' } });

  it('exit 1 on destructive SQL naming file:line; 0 when clean; 0 with the label (still printing the findings); 2 on a missing file', () => {
    const r = run(['--files', bad]);
    expect(r.status).toBe(1);
    expect(r.stderr).toContain(`${bad}:1:`);
    expect(run(['--files', ok]).status).toBe(0);
    const l = run(['--files', bad], 'destructive-migration');
    expect(l.status).toBe(0);
    expect(l.stdout).toContain('ALLOWED');
    expect(run(['--files', join(dir, 'nope.sql')]).status).toBe(2);
    // mutation: a label that only contains the word must NOT unlock
    expect(run(['--files', bad], 'destructive-migrations').status).toBe(1);
  });

  it('git mode scans only files ADDED since the merge base (a destructive file already on main is not re-flagged)', () => {
    const repo = mkdtempSync(join(tmpdir(), 'mg-git-'));
    const g = (...a: string[]) => execFileSync('git', a, { cwd: repo, encoding: 'utf8', env: { ...process.env, GIT_DIR: undefined, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t' } });
    g('init', '-q', '-b', 'main');
    mkdirSync(join(repo, 'migrations'));
    writeFileSync(join(repo, 'migrations/0001.sql'), 'DROP TABLE legacy;');
    g('add', '.');
    g('commit', '-q', '-m', 'base');
    g('checkout', '-q', '-b', 'pr');
    const go = () => spawnSync('node', [CLI, '--base', 'main'], { cwd: repo, encoding: 'utf8', env: { ...process.env, GIT_DIR: undefined, PR_LABELS: '' } });
    writeFileSync(join(repo, 'migrations/0002.sql'), 'ALTER TABLE a ADD COLUMN b TEXT;');
    g('add', '.');
    g('commit', '-q', '-m', 'safe');
    expect(go().status).toBe(0);
    writeFileSync(join(repo, 'migrations/0003.sql'), 'ALTER TABLE a RENAME TO c;');
    g('add', '.');
    g('commit', '-q', '-m', 'bad');
    const r = go();
    expect(r.status).toBe(1);
    expect(r.stderr).toContain('migrations/0003.sql:1');
    expect(r.stderr).not.toContain('0001.sql');
  });
});
