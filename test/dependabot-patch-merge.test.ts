import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { skipReason } from '../ops/dependabot-patch-merge.mjs';

const dep = (name: string, type: string) => `- dependency-name: ${name}\n  dependency-version: 1.0.1\n  update-type: version-update:semver-${type}\n`;
const bot = [{ login: 'dependabot[bot]' }];
const pr = (over: Record<string, unknown> = {}) => ({
  isDraft: false,
  commits: [{ authors: bot, messageBody: `---\nupdated-dependencies:\n${dep('a', 'patch')}${dep('b', 'patch')}...` }],
  files: [{ path: 'package.json' }, { path: 'apps/x/package-lock.json' }],
  changedFiles: 2,
  ...over,
});

describe('dependabot-patch-merge picks only patch updates', () => {
  it('takes a patch-only Dependabot PR', () => expect(skipReason(pr())).toBeNull());
  it('leaves a minor update, even next to patches', () => {
    const commits = [{ authors: bot, messageBody: `${dep('a', 'patch')}${dep('b', 'minor')}` }];
    expect(skipReason(pr({ commits }))).toMatch(/patch/);
  });
  it('leaves a PR somebody else pushed to, one without the update list, and a draft', () => {
    const pushed = [...pr().commits, { authors: [{ login: 'someone' }], messageBody: dep('a', 'patch') }];
    expect(skipReason(pr({ commits: pushed }))).toMatch(/not by Dependabot/);
    expect(skipReason(pr({ commits: [{ authors: bot, messageBody: 'bump' }] }))).toMatch(/patch/);
    expect(skipReason(pr({ isDraft: true }))).toBe('draft');
  });
  it('leaves a PR that touches anything else, or whose file list is cut', () => {
    expect(skipReason(pr({ files: [{ path: '.github/workflows/ci.yml' }], changedFiles: 1 }))).toMatch(/not a dependency manifest/);
    expect(skipReason(pr({ changedFiles: 101 }))).toMatch(/incomplete/);
  });
});
