import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// Sister of no-personal-mailbox.test.ts. This repo is public (CLAUDE.md: no personal paths). What this guard covers: a macOS home path written
// out in a tracked text file, as `/Users/<name>` or as the Claude Code project-dir slug `-Users-<name>`, where <name> is not a placeholder
// listed here. It does NOT see Linux home paths, binary files or git history. Write `$HOME`, `~`, `<home-slug>` or one of the placeholders.
const PLACEHOLDER = new Set(['you', 'a', 'x', 'jane', 'jane.doe', 'user', 'username', 'name', 'me', 'someone', 'example', 'test', 'runner', 'shared', 'runneradmin']);
const HOME_PATH = /(?:\/Users\/|-Users-)([A-Za-z0-9][A-Za-z0-9._]*)/g;

export function personalHomePaths(text: string): string[] {
  return [...text.matchAll(HOME_PATH)].map((m) => m[1]!).filter((n) => !PLACEHOLDER.has(n.toLowerCase()));
}

const ROOT = resolve(__dirname, '..');

describe('no personal home path in a tracked text file, except the placeholders', () => {
  it('flags a real-looking user name in both forms', () => {
    expect(personalHomePaths('cd /Users/some.person/Desktop')).toEqual(['some.person']);
    expect(personalHomePaths('~/.claude/projects/-Users-somebody/memory')).toEqual(['somebody']);
    expect(personalHomePaths('/private/tmp/claude-501/-Users-somebody-Desktop-x')).toEqual(['somebody']);
  });
  it('passes the placeholders and the neutral spellings', () => {
    expect(personalHomePaths('/Users/you/Desktop /Users/a/.claude -Users-jane/x $HOME ~/ <home-slug> /Users/<name>')).toEqual([]);
  });
  it('no tracked file of this repo holds one', () => {
    const files = execFileSync('git', ['ls-files', '-z'], { cwd: ROOT, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }).split('\0').filter(Boolean);
    const hits: string[] = [];
    for (const f of files) {
      if (f === 'test/no-personal-home-path.test.ts') continue; // its own examples of a home path
      if (/\.(png|jpe?g|gif|webp|woff2?|ico|pdf|zip|mp4)$/i.test(f)) continue;
      let text: string;
      try { text = readFileSync(resolve(ROOT, f), 'utf8'); } catch { continue; }
      if (personalHomePaths(text).length) hits.push(f);
    }
    expect(hits, 'files holding a personal home path (names only)').toEqual([]);
  });
});
