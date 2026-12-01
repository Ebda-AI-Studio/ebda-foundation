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
  it('skips (does not fail) when a secret is missing, and the token only comes from secrets', () => {
    expect(body).toMatch(/::notice title=brain deploy skipped/);
    expect(body).toMatch(/CLOUDFLARE_API_TOKEN: \$\{\{ secrets\.CLOUDFLARE_API_TOKEN \}\}/);
    expect(body).not.toMatch(/CLOUDFLARE_API_TOKEN:\s*['"]?[A-Za-z0-9_-]{20,}/);
  });
  it('deploys through the committed script, not a re-invented command', () => {
    expect(body).toMatch(/bash os\/cloud\/brain\/scripts\/deploy\.sh\s*$/m);
  });
});
