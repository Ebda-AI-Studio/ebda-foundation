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
  // review round 1 (reviewer HOLD on #237): bypasses that returned []
  ['verify step commented out', sub(BASE, '      - name: Verify deploy (live headers and crons)\n        run: node ops/deploy-verify.mjs\n', '      # - name: Verify deploy (live headers and crons)\n      #   run: node ops/deploy-verify.mjs\n'), /^verify \(removed from job deploy/],
  ['rollback step commented out', sub(BASE, '      - name: Roll back the worker\n        run: npx wrangler rollback\n', '      # - name: Roll back the worker\n      #   run: npx wrangler rollback\n      - run: echo nothing\n'), /^rollback \(removed from job rollback/],
  ['verify command gutted with || true', sub(BASE, 'run: node ops/deploy-verify.mjs', 'run: node ops/deploy-verify.mjs || true'), /^gutted command \(\|\| true/],
  ['smoke command gutted with || true', sub(BASE, 'run: node scripts/smoke.mjs', 'run: node scripts/smoke.mjs || true'), /^gutted command \(\|\| true/],
  ['rollback command gutted with || true', sub(BASE, 'run: npx wrangler rollback', 'run: npx wrangler rollback || true'), /^gutted command \(\|\| true/],
  ["verify command replaced by run: 'true'", sub(BASE, 'run: node ops/deploy-verify.mjs', "run: 'true'"), /^gutted command \(a control step now only runs/],
  ['smoke command replaced by echo skipped', sub(BASE, 'run: node scripts/smoke.mjs', 'run: echo skipped'), /^gutted command \(a control step now only runs/],
  ['health loop ends exit 0 instead of exit 1', sub(BASE, '          exit 1\n', '          exit 0\n'), /^gutted command \(exit 1 turned into exit 0/],
  ["verify step gains a non-literal skip condition", sub(BASE, '      - name: Verify deploy (live headers and crons)\n', "      - name: Verify deploy (live headers and crons)\n        if: github.ref == 'refs/heads/never'\n"), /^verify \(switched off or conditioned/],
  ['smoke step gains an if: on the event name', sub(BASE, '      - name: Smoke test\n', "      - name: Smoke test\n        if: github.event_name == 'workflow_dispatch'\n"), /^smoke \(switched off or conditioned/],
  ['rollback if: failure() becomes cancelled()', sub(BASE, '    if: failure()\n', '    if: cancelled()\n'), /^rollback \(switched off or conditioned/],
  ['a control if: is reworded (any diff on the if is flagged)', sub(BASE, '    if: failure()\n', "    if: failure() && github.ref == 'refs/heads/main'\n"), /^rollback \(switched off or conditioned/],
  ['verify moved into a new job with no needs', sub(cut(BASE, '- name: Verify deploy', '  rollback:'), '  rollback:', '  late-check:\n    runs-on: x\n    timeout-minutes: 5\n    steps:\n      - name: Verify deploy (live headers and crons)\n        run: node ops/deploy-verify.mjs\n  rollback:'), /^verify \(job late-check carries it but does not depend on the deploy job/],
  ['verify moved into a new job that needs the deploy (it still left its job)', sub(cut(BASE, '- name: Verify deploy', '  rollback:'), '  rollback:', '  late-check:\n    runs-on: x\n    timeout-minutes: 5\n    needs: [deploy]\n    steps:\n      - name: Verify deploy (live headers and crons)\n        run: node ops/deploy-verify.mjs\n  rollback:'), /^verify \(removed from job deploy/],
  ['deploy trigger push removed', sub(BASE, '  push:\n    branches: [main]\n', '  workflow_dispatch:\n'), /^trigger \(on: lost push/],
  ['--dry-run added to the deploy command', sub(BASE, 'npx wrangler deploy', 'npx wrangler deploy --dry-run'), /^deploy command \(--dry-run added/],
  ['timeout decreased', sub(BASE, 'timeout-minutes: 20', 'timeout-minutes: 2'), /^timeout \(job deploy: 20 -> 2/],
  ['timeout deleted', sub(BASE, '    timeout-minutes: 20\n', ''), /^timeout \(job deploy: 20 -> none/],
  ['runs-on changed', sub(BASE, '  deploy:\n    runs-on: x', '  deploy:\n    runs-on: y'), /^runs-on \(job deploy changed/],
  ['concurrency deleted', sub(BASE, 'concurrency:\n  group: deploy\n', ''), /^concurrency/],
  ['CRLF file with the verify step removed', cut(BASE, '- name: Verify deploy', '  rollback:').replace(/\n/g, '\r\n'), /^verify \(removed/],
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

describe('weaken guard: residual bypasses (v0.4.7), each from a fixture file', () => {
  const fx = (n: string) => readFileSync(`test/fixtures/deploy-weaken/${n}`, 'utf8');
  const CASES: Array<[string, string, RegExp]> = [
    ['set +e prepended to the smoke step', 'set-plus-e.yml', /^errexit off/],
    ['exit 0 && prefix on the verify step', 'exit0-prefix.yml', /^early exit/],
    ['push branch filter changed to a never-matching branch', 'branch-never.yml', /^trigger branch filter \(push: branches lost main, now never\)/],
    ['the deploy command replaced by echo', 'deploy-echo.yml', /^deploy command \(removed from job deploy/],
    ['env SKIP_VERIFY: 1 on the verify step', 'env-skip.yml', /^skip flag/],
  ];
  for (const [name, file, re] of CASES) {
    it(`flags: ${name}`, () => {
      const r = weakened(BASE, fx(file)) as string[];
      expect(r.some((x) => re.test(x)), `${name}: ${r.join(' | ')}`).toBe(true);
    });
  }
  const ROUND2: Array<[string, string, RegExp]> = [
    ['exit 0 as its own line in a multi-line run block', 'exit0-own-line.yml', /^early exit \(a line that is only `exit 0`/],
    ['cmd || exit 0', 'exit0-or.yml', /^early exit \(`\|\| exit 0`/],
    ['set +eu', 'set-plus-eu.yml', /^errexit off/],
    ['set +ex', 'set-plus-ex.yml', /^errexit off/],
    ['set -u +e', 'set-minus-u-plus-e.yml', /^errexit off/],
    ['the deploy command only inside echo "..."', 'deploy-in-echo.yml', /^deploy command \(removed from job deploy/],
    ['the deploy command only in a trailing comment', 'deploy-in-comment.yml', /^deploy command \(removed from job deploy/],
    ['SKIP_SMOKE: 1 # temp (trailing comment)', 'env-skip-comment.yml', /^skip flag \(env/],
    ['SKIP_SMOKE: ${{ true }}', 'env-skip-expr.yml', /^skip flag \(env/],
    ['inline SKIP_SMOKE=1 node ...', 'env-skip-inline.yml', /^skip flag \(inline/],
    ['SKIP_SMOKE at job level env', 'env-skip-job.yml', /^skip flag \(env/],
    ['SKIP_VERIFY at workflow level env', 'env-skip-workflow.yml', /^skip flag \(env/],
    ["branches: [main, '!main']", 'branch-negated.yml', /^trigger branch filter \(push: branches now negates !main\)/],
    ["paths-ignore: ['**']", 'paths-ignore-all.yml', /^trigger paths filter \(push: paths-ignore now ignores everything/],
    ['a paths filter added to a trigger that had none', 'paths-added.yml', /^trigger paths filter \(push: a paths filter was added/],
  ];
  for (const [name, file, re] of ROUND2) {
    it(`flags (round 2): ${name}`, () => {
      const r = weakened(BASE, fx(file)) as string[];
      expect(r.some((x) => re.test(x)), `${name}: ${r.join(' | ')}`).toBe(true);
    });
  }
  it('round 2 benign: exit 0 && after grep inside the health loop is base behaviour; echo of a deploy name; paths-ignore of docs; set -e kept', () => {
    expect(weakened(BASE, sub(BASE, '      - name: Deploy worker\n', '      - run: echo "deploying with wrangler deploy next"\n      - name: Deploy worker\n'))).toEqual([]);
    expect(weakened(BASE, sub(BASE, 'branches: [main]', "branches: [main]\n    paths-ignore: ['docs/**']"))).toEqual([]);
    expect(weakened(BASE, sub(BASE, '        run: node scripts/smoke.mjs', '        run: |\n          set -eu\n          node scripts/smoke.mjs'))).toEqual([]);
    expect(weakened(BASE, sub(BASE, '        run: npm test', '        env:\n          CI: 1\n        run: npm test'))).toEqual([]);
  });
  it('flags: a push trigger with no filter gains branches-ignore: [main] (no-filter-base.yml -> branch-ignore.yml)', () => {
    const r = weakened(fx('no-filter-base.yml'), fx('branch-ignore.yml')) as string[];
    expect(r.some((x) => /^trigger branch filter \(push: branches-ignore now excludes main\)/.test(x)), r.join(' | ')).toBe(true);
    expect(weakened(fx('no-filter-base.yml'), fx('no-filter-base.yml'))).toEqual([]);
  });
  it('benign: a branch ADDED to the filter, set +e outside a control step, and a non-skip env var pass', () => {
    expect(weakened(BASE, sub(BASE, 'branches: [main]', 'branches: [main, release]'))).toEqual([]);
    expect(weakened(BASE, sub(BASE, '        run: npm test', '        run: |\n          set +e\n          npm test'))).toEqual([]);
    expect(weakened(BASE, sub(BASE, '        run: npx wrangler deploy', '        env:\n          NODE_ENV: production\n        run: npx wrangler deploy'))).toEqual([]);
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
    ['the whole file converted to CRLF', BASE.replace(/\n/g, '\r\n')],
    ['a trigger ADDED', sub(BASE, '  push:\n    branches: [main]\n', '  push:\n    branches: [main]\n  workflow_dispatch:\n')],
    ['timeout increased and a commented-out old step added', sub(sub(BASE, 'timeout-minutes: 20', 'timeout-minutes: 40'), '      - name: Deploy worker\n', '      # - name: Old verify\n      #   run: node ops/deploy-verify.mjs\n      - name: Deploy worker\n')],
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
