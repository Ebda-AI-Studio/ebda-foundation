#!/usr/bin/env node
// Is the live OS brain built from the same inputs as a commit? (Ruling BRAIN-DEPLOY-RED-1.) Reads the public /health, needs no secret, writes nothing.
// "Unknown" (unreachable, no commit, a commit this repo does not know, a +dirty build) is never "in sync".
//
// usage: node ops/brain-drift.mjs --health-url https://host/health [--sha <commit, default HEAD>]
// exit 0 = the live brain has the inputs of that commit; 1 = it has not, or nobody can tell; 2 = bad usage. Needs full git history.
import { execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

/** Everything the deployed Worker is built from. test/brain-drift.test.ts fails when the brain imports a file outside this list. */
export const BRAIN_INPUTS = ['os/cloud/brain', 'os/cloud/hands/providers', 'os/cloud/hands/lib/pr-triage.mjs', 'os/config', 'os/ops/lib/os-config.sh', 'os/ops/lib/ebda-logs-core.mjs', 'packages/foundation/src/instapay-digest.ts', 'packages/foundation/src/cf-cost.ts'];

const git = (cwd, ...args) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();

/** Compare the commit /health reported with `sha`. Returns { inSync, why }. */
export function compare({ live, sha, cwd = process.cwd() }) {
  if (!live) return { inSync: false, why: 'the live brain did not report a commit' };
  if (!/^[0-9a-f]{40}$/.test(live)) return { inSync: false, why: `the live commit ${JSON.stringify(live.slice(0, 60))} is not a clean commit id` };
  try {
    git(cwd, 'cat-file', '-e', `${live}^{commit}`);
  } catch {
    return { inSync: false, why: `the live commit ${live} is not in this repo's history` };
  }
  const changed = git(cwd, 'diff', '--name-only', live, sha, '--', ...BRAIN_INPUTS).split('\n').filter(Boolean);
  if (changed.length === 0) return { inSync: true, why: `live ${live.slice(0, 9)} has the same brain inputs as ${sha.slice(0, 9)}` };
  const last = git(cwd, 'log', '-1', '--format=%h', sha, '--', ...BRAIN_INPUTS);
  return { inSync: false, why: `live ${live.slice(0, 9)} is behind: ${changed.length} brain input file(s) differ from ${sha.slice(0, 9)} (last input change ${last}), e.g. ${changed.slice(0, 3).join(', ')}` };
}

/** The commit /health reports, or '' when it cannot be read. */
export async function liveCommit(url, fetchImpl = fetch) {
  for (let i = 0; i < 3; i++) {
    try {
      const r = await fetchImpl(url, { signal: AbortSignal.timeout(20_000) });
      if (r.ok) return String((await r.json()).commit ?? '');
    } catch { /* try again */ }
  }
  return '';
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const val = (n) => (process.argv.includes(n) ? process.argv[process.argv.indexOf(n) + 1] : undefined);
  const url = val('--health-url');
  if (!url) { console.error('usage: brain-drift.mjs --health-url <url> [--sha <commit>]'); process.exit(2); }
  const r = compare({ live: await liveCommit(url), sha: git(process.cwd(), 'rev-parse', `${val('--sha') ?? 'HEAD'}^{commit}`) });
  console.log(`brain-drift: ${r.inSync ? 'in sync' : 'NOT in sync'}: ${r.why}`);
  process.exit(r.inSync ? 0 : 1);
}
