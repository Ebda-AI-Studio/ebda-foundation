import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';

const wf = readFileSync(new URL('../.github/workflows/cf-brain-deploy.yml', import.meta.url), 'utf8');
// the executable part only: comments may mention anything
const body = wf.split('\n').filter((l) => !/^\s*#/.test(l)).join('\n');

describe('cf-brain-deploy keeps its safety properties (rules D07-008, D02-013)', () => {
  it('waits for CI on main and never cancels a running deploy', () => {
    expect(body).toMatch(/workflow_run:\s*\n\s*workflows: \[CI\]/);
    expect(body).toMatch(/branches: \[main\]/);
    expect(body).toMatch(/group: cf-brain-deploy\s*\n\s*cancel-in-progress: false/);
    expect(body).toMatch(/workflow_run\.conclusion == 'success'/);
  });
  it('verifies live /health commit == the deployed sha', () => {
    expect(body).toMatch(/\/health/);
    expect(body).toMatch(/\[ "\$got" = "\$SHA" \]/);
    expect(body).toMatch(/steps\.deploy\.outcome == 'success'/);
  });
  it('rolls back on a failed verification, and only after a successful deploy', () => {
    expect(body).toMatch(/if: failure\(\) && steps\.deploy\.outcome == 'success' && steps\.verify\.outcome == 'failure'/);
    expect(body).toMatch(/wrangler rollback --name ebda-os-brain/);
  });
  // the shell of the named step, run for real: a regex cannot tell a red step from a green one
  const stepScript = (name: string) => {
    const after = wf.split(`- name: ${name}`)[1]!.split('        run: |\n')[1]!;
    const lines = after.split('\n');
    const end = lines.findIndex((l) => l.trim() !== '' && !l.startsWith('          '));
    return lines.slice(0, end).map((l) => l.slice(10)).join('\n');
  };
  const runStep = (env: Record<string, string>) => spawnSync('bash', ['-e', '-c', stepScript('A deploy is needed, are the deploy secrets configured? (missing = red)')], { encoding: 'utf8', env: { PATH: process.env.PATH!, GITHUB_STEP_SUMMARY: '/dev/null', ...env } });
  const ALL = { CLOUDFLARE_API_TOKEN: 'x', CLOUDFLARE_ACCOUNT_ID: 'x', OS_BRAIN_KV_ID: 'x', OS_BRAIN_HOST: 'x' };
  it('a needed deploy with a missing secret is red and names it; with all of them it goes on', () => {
    expect(runStep(ALL).status).toBe(0);
    for (const k of Object.keys(ALL)) {
      const r = runStep({ ...ALL, [k]: '' });
      expect(r.status, k).toBe(1);
      expect(r.stdout).toContain(k);
    }
  });
  it('asks the live brain before the secrets, so missing secrets cannot skip the question; and once a day', () => {
    const at = (s: string) => body.indexOf(s);
    expect(at('id: live')).toBeGreaterThan(0);
    expect(at('id: live')).toBeLessThan(at('are the deploy secrets configured?'));
    expect(body).not.toMatch(/steps\.cfg\./);
    expect(body).toMatch(/id: gate\s*\n\s*run:/);
    expect(body).toMatch(/schedule:\s*\n\s*- cron:/);
    expect(body).toMatch(/- run: node ops\/brain-drift\.mjs --health-url https:\/\/os\.ebda\.app\/health\s*$/m);
    expect(body).not.toMatch(/continue-on-error/);
  });
  it('the token only comes from secrets', () => {
    expect(body).toMatch(/CLOUDFLARE_API_TOKEN: \$\{\{ secrets\.CLOUDFLARE_API_TOKEN \}\}/);
    expect(body).not.toMatch(/CLOUDFLARE_API_TOKEN:\s*['"]?[A-Za-z0-9_-]{20,}/);
  });
  it('deploys through the committed script, not a re-invented command', () => {
    expect(body).toMatch(/bash os\/cloud\/brain\/scripts\/deploy\.sh\s*$/m);
  });
});
