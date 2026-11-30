import { describe, it, expect } from 'vitest';
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';

// minimal CODEOWNERS (gitignore-style) matcher: last matching rule wins
function rules(text: string) {
  return text
    .split('\n')
    .map((l) => l.trim())
    .filter((l) => l && !l.startsWith('#'))
    .map((l) => {
      const [pattern = '', ...owners] = l.split(/\s+/);
      return { pattern, owners, re: toRegex(pattern) };
    });
}
function toRegex(pat: string): RegExp {
  const anchored = pat.startsWith('/') || pat.slice(0, -1).includes('/');
  const dirOnly = pat.endsWith('/');
  const body = pat.replace(/^\//, '').replace(/\/$/, '');
  let re = '';
  for (let i = 0; i < body.length; i++) {
    const c = body[i] ?? '';
    if (c === '*' && body[i + 1] === '*') {
      if (body[i + 2] === '/') { re += '(?:.*/)?'; i += 2; } else { re += '.*'; i += 1; }
    } else if (c === '*') re += '[^/]*';
    else if (c === '?') re += '[^/]';
    else re += c.replace(/[.+^${}()|[\]\\]/g, '\\$&');
  }
  const prefix = anchored ? '^' : '^(?:.*/)?';
  // a directory pattern owns everything under it; a file pattern owns the file (and, if it names a dir, its contents)
  return new RegExp(`${prefix}${re}${dirOnly ? '/.*' : '(?:/.*)?'}$`);
}
function ownersOf(rs: ReturnType<typeof rules>, path: string): string[] {
  let hit: string[] = [];
  for (const r of rs) if (r.re.test(path)) hit = r.owners;
  return hit;
}
const ownersAt = (text: string, path: string) => ownersOf(rules(text), path);

// a catch-all `*` would make every path "covered"; coverage is judged on the rules WITHOUT it
const withoutDefault = (text: string) => text.split('\n').filter((l) => !/^\*\s/.test(l.trim())).join('\n');

const FOUNDATION_REQUIRED = [
  '.github/workflows/ci.yml', '.github/CODEOWNERS', '.github/dependabot.yml',
  'create/skeleton/.github/workflows/ci.yml',
  'ops/merge-gate.sh', 'os/ops/merge-gate.sh', 'os/ops/hooks/block-no-verify.sh', 'os/cloud/brain/src/dash-auth.ts', 'os/cloud/hands/lib/auth.mjs',
  'ci/pr-quality/visual-gate.mjs', 'lib/foundation.mjs',
  'os/standard/auth.md', 'os/standard/auth-token-lifecycle.md', 'os/standard/js-ts-authz.md', 'os/standard/webhook-signature.md',
];

describe('CODEOWNERS (canon D05-044, D07-007)', () => {
  it('exists at .github/CODEOWNERS', () => expect(existsSync('.github/CODEOWNERS')).toBe(true));

  it('every owner is an @handle or @org/team', () => {
    for (const r of rules(readFileSync('.github/CODEOWNERS', 'utf8'))) {
      expect(r.owners.length, r.pattern).toBeGreaterThan(0);
      for (const o of r.owners) expect(o, r.pattern).toMatch(/^@[A-Za-z0-9][A-Za-z0-9-]*(\/[A-Za-z0-9._-]+)?$/);
    }
  });

  it('the gate-critical paths are owned by a specific rule (not just the catch-all)', () => {
    const text = withoutDefault(readFileSync('.github/CODEOWNERS', 'utf8'));
    for (const p of FOUNDATION_REQUIRED) expect(ownersAt(text, p), p).not.toEqual([]);
  });

  it('every tracked file under the required directories has an owner', () => {
    const text = withoutDefault(readFileSync('.github/CODEOWNERS', 'utf8'));
    const tracked = execFileSync('git', ['ls-files', '.github', 'ops', 'os/ops', 'os/cloud', 'ci', 'lib', 'create/skeleton/.github'], { encoding: 'utf8' }).split('\n').filter(Boolean);
    expect(tracked.length).toBeGreaterThan(50);
    expect(tracked.filter((p) => ownersAt(text, p).length === 0)).toEqual([]);
  });

  it('a path no rule names is NOT owned by the specific rules (the matcher can say no)', () => {
    const text = withoutDefault(readFileSync('.github/CODEOWNERS', 'utf8'));
    expect(ownersAt(text, 'docs/plans/x.md')).toEqual([]);
    expect(ownersAt(text, 'os/standard/pr-quality.md')).toEqual([]);
  });

  it('the ebda-store and ebda-whatsapp templates exist and cover their gate paths', () => {
    const store = withoutDefault(readFileSync('docs/codeowners/ebda-store.CODEOWNERS', 'utf8'));
    for (const p of ['.github/workflows/ci.yml', 'scripts/ci/pre-push-extra.sh', 'packages/cf-schema/migrations/0001.sql', 'packages/database/schema.ts', 'apps/api/src/middleware/auth.ts', 'apps/api/src/routes/payments.ts', 'apps/api/src/routes/paymob-webhook.ts', 'foundation.lock.json', 'apps/api/wrangler.jsonc'])
      expect(ownersAt(store, p), `store ${p}`).not.toEqual([]);
    const chat = withoutDefault(readFileSync('docs/codeowners/ebda-whatsapp.CODEOWNERS', 'utf8'));
    for (const p of ['.github/workflows/cf-deploy.yml', 'scripts/ci/x.mjs', 'migrations/0001_init.sql', 'src/routes/webhook.ts', 'src/core/auth.ts', 'src/env.ts', 'foundation.lock.json', 'wrangler.jsonc'])
      expect(ownersAt(chat, p), `chat ${p}`).not.toEqual([]);
  });
});
