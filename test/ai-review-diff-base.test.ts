import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';

const wf = readFileSync(resolve(__dirname, '../.github/workflows/ai-review.yml'), 'utf8');
const made: string[] = [];
afterAll(() => made.forEach((d) => rmSync(d, { recursive: true, force: true })));

describe('AI review measures the PR own diff (register G53)', () => {
  it('a base that moved on after the branch does not count into the diff or the size', () => {
    const d = mkdtempSync(join(tmpdir(), 'ai-diff-'));
    made.push(d);
    const git = (...a: string[]) =>
      execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...a], { cwd: d, encoding: 'utf8' });
    const commit = (file: string) => {
      writeFileSync(join(d, file), `${file}\n`);
      git('add', file);
      git('commit', '-qm', file);
    };
    git('init', '-qb', 'main');
    commit('base.txt');
    git('checkout', '-qb', 'pr');
    commit('mine.txt');
    git('checkout', '-q', 'main');
    commit('theirs.txt');
    git('update-ref', 'refs/remotes/origin/main', 'main');
    git('update-ref', 'refs/pr/head', 'pr');
    // every command the workflow uses to pick the reviewed paths and the reviewed diff, run as written
    const commands = [...wf.matchAll(/^\s+git diff (.+?) > (?:changed\.txt|pr\.diff)$/gm)].map((m) => m[1]!);
    expect(commands.length).toBeGreaterThanOrEqual(2);
    for (const args of commands) {
      const argv = args.split(' ').map((a) => a.replaceAll('"', '').replace('$BASE_REF', 'main'));
      const out = git('diff', ...argv);
      expect(out).toContain('mine.txt');
      expect(out).not.toContain('theirs.txt');
    }
  });
});
