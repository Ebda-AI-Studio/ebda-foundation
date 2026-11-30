import { describe, it, expect } from 'vitest';
import { execFileSync, spawnSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { weakened, parseJobs, tally, check } from '../ci/deploy-change/weaken-guard.mjs';

const BASE = readFileSync('test/fixtures/deploy-weaken/base.yml', 'utf8');
/** cut the lines from the one containing `from` up to (not including) the one containing `to` */
const cut = (text: string, from: string, to: string) => {
  const l = text.split('\n');
  const a = l.findIndex((x) => x.includes(from));
  const b = l.findIndex((x, i) => i > a && x.includes(to));
  if (a < 0 || b < 0) throw new Error(`fixture markers not found: ${from} / ${to}`);
  return [...l.slice(0, a), ...l.slice(b)].join('\n');
};
const sub = (text: string, a: string, b: string) => { if (!text.includes(a)) throw new Error(`fixture text not found: ${a}`); return text.replace(a, b); };

// one variant per control, each deletes or disables it: every one must flag
const VARIANTS: Array<[string, string, RegExp]> = [
  ['verify step deleted', cut(BASE, '- name: Verify deploy', '  rollback:'), /^verify \(removed/],
  ['smoke step deleted', cut(BASE, '- name: Smoke test', '      - name: Verify deploy'), /^smoke \(removed/],
  ['health-commit wait deleted', cut(BASE, '- name: Wait for /health', '      - name: Smoke test'), /^health-commit \(removed/],
  ['rollback step deleted', BASE.slice(0, BASE.indexOf('    steps:\n      - name: Roll back')) + '    steps:\n      - run: echo nothing\n', /^rollback \(removed/],
  ['rollback job deleted', BASE.slice(0, BASE.indexOf('  rollback:')), /^rollback \(removed/],
  ['needs ordering dropped (deploy no longer needs test)', sub(BASE, '    needs: [test]\n', ''), /^needs \(job deploy no longer needs test\)/],
  ['needs ordering dropped (list form)', sub(BASE, '    needs:\n      - deploy\n', ''), /^needs \(job rollback no longer needs deploy\)/],
  ['verify step switched off with if: false', sub(BASE, '      - name: Verify deploy (live headers and crons)\n', '      - name: Verify deploy (live headers and crons)\n        if: false\n'), /^verify \(switched off/],
  ['smoke step switched off with if: ${{ false }}', sub(BASE, '      - name: Smoke test\n', '      - name: Smoke test\n        if: ${{ false }}\n'), /^smoke \(switched off/],
  ['verify step gains continue-on-error', sub(BASE, '      - name: Verify deploy (live headers and crons)\n', '      - name: Verify deploy (live headers and crons)\n        continue-on-error: true\n'), /^verify \(switched off/],
  ['rollback job switched off at job level', sub(BASE, '    if: failure()\n', '    if: false\n'), /^rollback \(switched off/],
  ['the deploy workflow is deleted', '', /^workflow/],
  ['verify step replaced by an echo', sub(BASE, 'run: node ops/deploy-verify.mjs', 'run: echo ok').replace('- name: Verify deploy (live headers and crons)', '- name: Done'), /^verify \(removed/],
];

describe('weaken guard: every deploy control, once removed or switched off, is flagged (canon D07-008/D07-011)', () => {
  it('the base fixture has all four controls and weakens nothing against itself', () => {
    const t = tally(parseJobs(BASE));
    for (const c of ['verify', 'rollback', 'health-commit', 'smoke']) expect(t[c].n, c).toBeGreaterThan(0);
    expect(weakened(BASE, BASE)).toEqual([]);
  });
  for (const [name, after, re] of VARIANTS) {
    it(`flags: ${name}`, () => {
      const r = weakened(BASE, after) as string[];
      expect(r.length, name).toBeGreaterThan(0);
      expect(r.some((x) => re.test(x)), `${name}: ${r.join(' | ')}`).toBe(true);
    });
  }
  it('removing a job that others needed is flagged as a needs change', () => {
    const noTest = cut(BASE, '  test:', '  deploy:').replace('    needs: [test]\n', '    needs: [test]\n');
    expect((weakened(BASE, noTest) as string[]).some((x) => /needs \(job test was removed; deploy depended on it\)/.test(x))).toBe(true);
  });
});

describe('weaken guard: benign edits are not flagged', () => {
  const BENIGN: Array<[string, string]> = [
    ['a changed timeout and a new env var', sub(sub(BASE, 'timeout-minutes: 20', 'timeout-minutes: 30'), '        run: npx wrangler deploy', '        env:\n          NODE_ENV: production\n        run: npx wrangler deploy')],
    ['a new step added before deploy', sub(BASE, '      - name: Deploy worker\n', '      - name: Build\n        run: npm run build\n      - name: Deploy worker\n')],
    ['a new extra verify step added (more control, not less)', sub(BASE, '      - name: Smoke test\n', '      - name: Verify crons\n        run: node ops/deploy-verify.mjs --crons\n      - name: Smoke test\n')],
    ['a verify step reworded but still a verify step', sub(BASE, 'Verify deploy (live headers and crons)', 'Verify deploy (live headers, crons, commit)')],
    ['a needs entry ADDED', sub(BASE, '    needs: [test]\n', '    needs: [test, lint]\n')],
    ['comments and whitespace only', `# a note\n${BASE}\n\n`],
    ['an unrelated step switched off (checkout step with if: false in test job)', sub(BASE, '  test:\n    runs-on: x\n    timeout-minutes: 10\n    steps:\n      - uses', '  test:\n    runs-on: x\n    timeout-minutes: 10\n    steps:\n      - if: false\n        uses')],
    ['a brand new workflow (no base)', BASE],
  ];
  for (const [name, after] of BENIGN) it(`passes: ${name}`, () => expect(weakened(name.startsWith('a brand new') ? '' : BASE, after)).toEqual([]));
});

describe('weaken guard: the label decides', () => {
  const files = [{ file: '.github/workflows/cf-api-deploy.yml', before: BASE, after: cut(BASE, '- name: Smoke test', '      - name: Verify deploy') }];
  it('a weakening diff fails without the label and passes with it; a benign diff passes without', () => {
    expect(check({ files, labels: [], config: {} }).ok).toBe(false);
    expect(check({ files, labels: ['deploy-change'], config: {} }).ok).toBe(true);
    expect(check({ files: [{ file: 'x', before: BASE, after: BASE }], labels: [], config: {} }).ok).toBe(true);
  });
});

describe('weaken guard CLI on a real git repo', () => {
  const run = (cwd: string, base: string, labels: string) => spawnSync('node', [resolve('ci/deploy-change/weaken-guard.mjs'), '--base', base, '--labels', labels, '--config', resolve('ci/deploy-change/weaken-paths.json')], { cwd, encoding: 'utf8' });
  it('exit 1 when a deploy workflow loses its verify step and no label; 0 with the label; 0 for a non-workflow file; 2 without --base', () => {
    const d = mkdtempSync(join(tmpdir(), 'wg-'));
    const g = (...a: string[]) => execFileSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@t', ...a], { cwd: d, encoding: 'utf8', env: Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_'))) }).trim();
    try {
      g('init', '-q', '-b', 'main');
      mkdirSync(join(d, '.github/workflows'), { recursive: true });
      writeFileSync(join(d, '.github/workflows/cf-api-deploy.yml'), BASE);
      g('add', '.'); g('commit', '-qm', 'base');
      const base = g('rev-parse', 'HEAD');
      g('checkout', '-qb', 'pr');
      writeFileSync(join(d, 'README.md'), 'x'); g('add', 'README.md'); g('commit', '-qm', 'doc');
      expect(run(d, base, '[]').status).toBe(0);
      writeFileSync(join(d, '.github/workflows/cf-api-deploy.yml'), cut(BASE, '- name: Verify deploy', '  rollback:'));
      g('add', '.'); g('commit', '-qm', 'weaken');
      const r = run(d, base, '[]');
      expect(r.status).toBe(1);
      expect(r.stderr).toMatch(/cf-api-deploy\.yml weakens: verify \(removed/);
      expect(run(d, base, '["deploy-change"]').status).toBe(0);
      expect(spawnSync('node', [resolve('ci/deploy-change/weaken-guard.mjs')], { cwd: d, encoding: 'utf8' }).status).toBe(2);
    } finally { rmSync(d, { recursive: true, force: true }); }
  });
});
