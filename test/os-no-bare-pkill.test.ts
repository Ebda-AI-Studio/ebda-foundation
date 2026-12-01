import { describe, it, expect } from 'vitest';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

// The ~/bin pkill/killall wrappers refuse pattern kills. A legitimate PID- or uid-scoped caller must name the absolute binary
// (/usr/bin/pkill), so a bare `pkill` / `killall` anywhere in os/ is either a silent no-op on the Mac or a pattern kill. This test fails on both.
const ROOT = join(__dirname, '..');
// files that talk ABOUT the words as data: the pattern-kill guard hook and its own fixtures
const DATA_FILES = new Set(['os/ops/hooks/block-pkill-pattern.sh', 'os/ops/tests/block-pkill-pattern.test.sh', 'os/tests/hook-boundary.test.sh', 'os/cloud/hands/test/job.test.mjs']);
const BARE = /(?<![\w/.-])(pkill|killall5?)(?![\w-])/;

function bareKillLines(files: string[], read: (f: string) => string): string[] {
  const hits: string[] = [];
  for (const f of files) {
    if (DATA_FILES.has(f)) continue;
    read(f)
      .split('\n')
      .forEach((line, i) => {
        if (BARE.test(line)) hits.push(`${f}:${i + 1}: ${line.trim().slice(0, 120)}`);
      });
  }
  return hits;
}

function osFiles(): string[] {
  return execFileSync('git', ['ls-files', 'os'], { cwd: ROOT, encoding: 'utf8' })
    .split('\n')
    .filter((f) => f && /\.(sh|mjs|js|ts|mts|py|plist|ya?ml|json)$/.test(f));
}

describe('os/ never calls a bare pkill or killall', () => {
  it('every pkill/killall in os/ is the absolute /usr/bin path', () => {
    expect(bareKillLines(osFiles(), (f) => readFileSync(join(ROOT, f), 'utf8'))).toEqual([]);
  });
  it('the detector flags bare calls and accepts the absolute path', () => {
    const read = (f: string) => ({ a: '  pkill -TERM -P 1', b: 'x=1 killall node', c: '/usr/bin/pkill -KILL -P 1', d: "exec('/usr/bin/pkill', [])", e: "exec('pkill', [])" })[f] ?? '';
    expect(bareKillLines(['a', 'b', 'c', 'd', 'e'], read).map((h) => h[0])).toEqual(['a', 'b', 'e']);
  });
});
