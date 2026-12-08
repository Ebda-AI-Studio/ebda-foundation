import { describe, expect, it } from 'vitest';
import { existsSync, mkdtempSync, readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
// @ts-expect-error plain .mjs without types
import { namesFor, reservedSlugs, resolveIdentity } from '../create/new.mjs';
// @ts-expect-error plain .mjs without types
import { OPS_FILES } from '../lib/foundation.mjs';

const ROOT = resolve(__dirname, '..');

describe('new', () => {
  it('derives names', () => {
    expect(namesFor('ebda-crm')).toMatchObject({ slug: 'crm', host: 'crm.ebda.app', displayEn: 'Ebda CRM', displayAr: 'ابدأ CRM' });
    expect(namesFor('ebda-sandbox').displayEn).toBe('Ebda Sandbox');
  });
  it('refuses names that are not ebda-<x>', () => {
    expect(() => namesFor('crm')).toThrow(/ebda-crm/);
    expect(() => namesFor('ebda-')).toThrow();
  });
  it('the reserved list covers every Ebda product host', () => {
    for (const slug of ['crm', 'erp', 'wa', 'accounts', 'help', 'docs', 'status', 'store']) expect(reservedSlugs(), slug).toContain(slug);
  });
  it('refuses to scaffold a product whose slug is not reserved', () => {
    const out = join(mkdtempSync(join(tmpdir(), 'fnd-new-')), 'ebda-sandbox');
    expect(() => execFileSync('node', [join(ROOT, 'bin/ebda-foundation.mjs'), 'new', 'ebda-sandbox', '--no-remote', '--no-install', '--out', out], { encoding: 'utf8', stdio: 'pipe' })).toThrow(/RESERVED_SLUGS/);
    expect(existsSync(out)).toBe(false);
  });
  // The first commit's author is the person running `new`: from the arguments, else from git config. Never a name or address written into this public repo.
  it('the author comes from the arguments first, then from git config, and is missing loudly', () => {
    const cfg = (k: string) => ({ 'user.name': 'Config Name', 'user.email': 'config@example.test' })[k];
    expect(resolveIdentity(['--author-name', 'Arg Name', '--author-email', 'arg@example.test'], cfg)).toEqual({ name: 'Arg Name', email: 'arg@example.test' });
    expect(resolveIdentity([], cfg)).toEqual({ name: 'Config Name', email: 'config@example.test' });
    expect(resolveIdentity(['--author-email', 'arg@example.test'], cfg)).toEqual({ name: 'Config Name', email: 'arg@example.test' });
    expect(() => resolveIdentity([], () => undefined)).toThrow(/--author-name.*--author-email|git config user\./);
    expect(() => resolveIdentity(['--author-name', 'Only Name'], () => undefined)).toThrow(/email/);
  });
  it('refuses to scaffold without an author, and leaves nothing behind', () => {
    const out = join(mkdtempSync(join(tmpdir(), 'fnd-new-')), 'ebda-crm');
    const empty = mkdtempSync(join(tmpdir(), 'fnd-home-'));
    const env = { PATH: process.env.PATH, HOME: empty, GIT_CONFIG_GLOBAL: join(empty, 'none'), GIT_CONFIG_NOSYSTEM: '1' };
    expect(() => execFileSync('node', [join(ROOT, 'bin/ebda-foundation.mjs'), 'new', 'ebda-crm', '--no-remote', '--no-install', '--out', out], { encoding: 'utf8', stdio: 'pipe', env, cwd: empty })).toThrow(/author/);
    expect(existsSync(out)).toBe(false);
  });
  it('the scaffold script holds no e-mail address of its own', () => {
    expect(readFileSync(join(ROOT, 'create/new.mjs'), 'utf8')).not.toMatch(/[A-Za-z0-9._+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}/);
  });
  it('scaffolds a repo with the vendored foundation and a passing lock (no remote, no install)', () => {
    const out = join(mkdtempSync(join(tmpdir(), 'fnd-new-')), 'ebda-crm');
    const r = execFileSync('node', [join(ROOT, 'bin/ebda-foundation.mjs'), 'new', 'ebda-crm', '--no-remote', '--no-install', '--out', out, '--author-name', 'Test Author', '--author-email', 'author@example.test'], { encoding: 'utf8' });
    expect(r).toContain('Ebda CRM created');
    expect(execFileSync('git', ['log', '--format=%an <%ae>'], { cwd: out, encoding: 'utf8' }).trim()).toBe('Test Author <author@example.test>');
    for (const f of ['package.json', 'wrangler.jsonc', 'CLAUDE.md', 'foundation.lock.json', 'foundation/phone.ts', 'test/foundation-parity.test.ts', 'src/index.ts', '.github/workflows/ci.yml']) expect(existsSync(join(out, f)), f).toBe(true);
    // CANON-IN-TEMPLATE-1: the product starts with the canon (pointer, the first rules by id) and with the gates that enforce it
    const rules = readFileSync(join(out, 'CLAUDE.md'), 'utf8');
    for (const id of ['EBDA-CANON.md', 'DECISIONS.md', 'D01-004', 'M02', 'M03', 'D05-002', 'D09-001', 'D09-033', 'D05-025', 'M13', 'D09-050', 'D07-021', 'D07-011', 'M11', 'M07', 'D12-002', 'D12-016']) expect(rules, id).toContain(id);
    expect(Buffer.byteLength(rules)).toBeLessThan(16_384);
    for (const f of OPS_FILES as string[]) expect(existsSync(join(out, 'scripts/foundation', f)), f).toBe(true);
    const wrangler = readFileSync(join(out, 'wrangler.jsonc'), 'utf8');
    expect(wrangler).toContain('"name": "ebda-crm"');
    expect(readFileSync(join(out, 'src/index.ts'), 'utf8')).not.toContain('{{');
    expect(execFileSync('node', [join(ROOT, 'bin/ebda-foundation.mjs'), 'check', '--target', out], { encoding: 'utf8' })).toContain('in sync');
    expect(execFileSync('git', ['log', '--format=%s'], { cwd: out, encoding: 'utf8' })).toContain(`chore: init ebda-crm from ebda-foundation v${JSON.parse(readFileSync(join(ROOT, 'packages/foundation/package.json'), 'utf8')).version}`);
  });
});
