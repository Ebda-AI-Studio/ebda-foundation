import { execFileSync, spawnSync } from 'node:child_process';
import { cpSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { afterAll, describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { BRAIN_INPUTS } from '../ops/brain-drift.mjs';

const ROOT = resolve(__dirname, '..');
const read = (p: string) => readFileSync(join(ROOT, p), 'utf8');
const ci = read('.github/workflows/ci.yml');
const job = (id: string) => ci.split(new RegExp(`^  ${id}:\\n`, 'm'))[1]!.split(/^  [a-z-]+:\n/m)[0]!;
const made: string[] = [];
afterAll(() => { for (const d of made) rmSync(d, { recursive: true, force: true }); });

describe('repo-wide guards run on every PR (REPO-WIDE-GUARDS-1)', () => {
  it('the unfiltered test job runs them, with no condition and no path filter', () => {
    const t = job('test');
    expect(t).toMatch(/^      - run: bash os\/tests\/repo-wide\.sh$/m);
    expect(t).not.toMatch(/steps\.\w+\.outputs/);
    expect(t).not.toMatch(/continue-on-error/);
    expect(ci.split('\njobs:')[0]).not.toMatch(/paths(-ignore)?:/);
  });
  it('every guard in os/tests that reads files outside os/ is in the list', () => {
    const list = /^for t in (.+); do$/m.exec(read('os/tests/repo-wide.sh'))![1]!.split(' ');
    const outside = readdirSync(join(ROOT, 'os/tests')).filter((f) => f.endsWith('.test.sh')).filter((f) => {
      const src = read(`os/tests/${f}`).split('\n').filter((l) => !/^\s*#/.test(l)).join('\n');
      return /\$ROOT\/(?!os\/|os")[A-Za-z.]/.test(src) || /git ls-files(?! '?os\/| \.superpowers)/.test(src);
    }).map((f) => f.replace('.test.sh', ''));
    expect(outside.length).toBeGreaterThanOrEqual(4);
    expect(outside.filter((f) => !list.includes(f))).toEqual([]);
  });
  it('a predecessor name in a docs-only change fails the guard the test job runs', () => {
    const d = mkdtempSync(join(tmpdir(), 'repo-wide-'));
    made.push(d);
    mkdirSync(join(d, 'os/tests'), { recursive: true });
    mkdirSync(join(d, 'docs'));
    cpSync(join(ROOT, 'os/tests/no-force-strings.test.sh'), join(d, 'os/tests/no-force-strings.test.sh'));
    execFileSync('git', ['init', '-q'], { cwd: d });
    const run = () => spawnSync('bash', [join(d, 'os/tests/no-force-strings.test.sh')], { encoding: 'utf8' }).status;
    writeFileSync(join(d, 'docs/a.md'), 'clean\n');
    expect(run()).toBe(0);
    writeFileSync(join(d, 'docs/a.md'), `${['Force', 'AI'].join(' ')}\n`); // joined at run time: this file is scanned too
    expect(run()).toBe(1);
  });
  it('the brain job also runs when a brain input outside os/cloud/ changes', () => {
    const re = new RegExp(/grep -Eq '([^']+)'/.exec(job('brain'))![1]!);
    for (const p of BRAIN_INPUTS as string[]) expect(re.test(p.includes('.') ? p : `${p}/x`), p).toBe(true);
    expect(re.test('docs/a.md')).toBe(false);
  });
});
